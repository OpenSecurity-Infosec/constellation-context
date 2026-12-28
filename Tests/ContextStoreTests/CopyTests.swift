@testable import ContextStore
import ContextDomain
import ContextVault
import CryptoKit
import Foundation
import Testing

let copyNote = """
---
client: Larkspur
odd: [ kept,  as is ]
---
# Larkspur report

## Summary
What we tested and when

## Findings, worst first
Four findings, one after another

The guest Wi-Fi reaches the admin page.


## What to fix
- [ ] split the guest network
- [ ] new password for the switch

## How we tested
Two pages of it

"""

let attackReply = """
# Larkspur report

## One evening on the guest Wi-Fi
A visitor gets to the admin page in four steps

## Where it could have been stopped
Each finding, at the step it matters

## What to fix
- [ ] split the guest network
- [ ] new password for the switch

## How we tested
Half a page
"""

private func file(_ original: String = copyNote, _ reply: String = attackReply, path: String = "Scratch/Larkspur report.md") throws -> CopiedFile {
    CopiedFile(path: path, original: original, changed: try #require(NotePieces(original).rewritten(reply)))
}

@Suite struct NotePiecesTests {
    @Test func aNoteIsItsHeadAndItsPieces() {
        let pieces = NotePieces(copyNote)
        #expect(pieces.text == copyNote && pieces.title == "Larkspur report")
        #expect(pieces.head.hasPrefix("---\nclient") && pieces.head.hasSuffix("# Larkspur report\n\n"))
        #expect(pieces.pieces.map(\.heading) == ["Summary", "Findings, worst first", "What to fix", "How we tested"])
        #expect(pieces.pieces[0].body == "What we tested and when")
        for text in ["", "\n\n", "Buy milk", "Title\n\none\n\ntwo\n", "## a\nx\n## b\ny", "# T\nintro\n## a\n### deep\n## b\n", "a\n```\n# no heading\n\nx\n```\n\nb", "---\na: 1\n---\n", "T\r\n\r\n## a\r\nx\r\n## b\r\n"] {
            #expect(NotePieces(text).text == LineEndings.plain(text), "\(text.debugDescription)")
        }
    }

    @Test func whereThereIsNoHeadingParagraphsArePieces() {
        let pieces = NotePieces("Kickoff\nPriya and Tom\nstart Monday\n\nwho owns the jump box?\n\n```\na\n\nb\n```\n")
        #expect(pieces.title == "Kickoff")
        #expect(pieces.pieces.map(\.words) == ["Priya and Tom\nstart Monday", "who owns the jump box?", "```\na\n\nb\n```"])
        // Equal headings from the top are pieces, and none of them is a title.
        #expect(NotePieces("## a\nx\n## b\ny").pieces.map(\.heading) == ["a", "b"])
        #expect(NotePieces("# no code\n```\n# not one\n```").pieces.count == 1)
    }

    /// The front matter and the title stay the person's, whatever comes back.
    @Test func aReplyNeverChangesTheHead() throws {
        let note = NotePieces(copyNote)
        for reply in [attackReply, "---\nclient: Halden\n---\n" + attackReply, attackReply.replacingOccurrences(of: "# Larkspur report", with: "# How a visitor became admin"), String(attackReply.dropFirst("# Larkspur report\n\n".count))] {
            let made = try #require(note.rewritten(reply))
            #expect(made.hasPrefix(note.head) && NotePieces(made, titled: true).pieces.count == 4, "\(made)")
            #expect(NotePieces(made, titled: true).pieces[0].heading == "One evening on the guest Wi-Fi")
        }
        #expect(note.rewritten(" \n# Larkspur report\n\n") == nil)
    }

    @Test func piecesAreKnownByWordsThenHeadingThenMostWords() {
        let note = NotePieces(copyNote).pieces
        let copy = NotePieces("""
        # Larkspur report
        ## How we tested
        Half a page
        ## Actions
        - [ ] split the guest network
        - [ ] new password for the switch
        ## Something else
        Nothing like any other of them at all
        ## summary
        What we tested and when
        """).pieces
        let match = PieceMatch(note: note, copy: copy)
        #expect(match.mine == [3, 2, nil, 0])
        #expect(match.moved.count == 2)
        // Small words in common don't make two pieces the same one.
        #expect(PieceMatch(note: note, copy: NotePieces(attackReply).pieces).mine == [nil, nil, 2, 3])
    }
}

@Suite struct CopyTakingTests {
    @Test func aNewPieceGoesWhereItIsPutAndNothingElseChanges() throws {
        let taking = CopyTaking(note: copyNote, file: try file())
        let findings = "## Findings, worst first", piece = "## Where it could have been stopped\nEach finding, at the step it matters\n\n"
        let above = try #require(taking.taking(1, at: .above(words: NotePieces(copyNote).pieces[1].words)))
        #expect(above.text == copyNote.replacingOccurrences(of: findings, with: piece + findings) && !above.keptYours)
        // At the end the note ends as it did.
        let end = try #require(taking.taking(1, at: .end))
        #expect(end.text == copyNote + "\n" + piece.dropLast(1))
        // Without a place: above what it comes before in the copy.
        let own = try #require(taking.taking(0, at: .own))
        #expect(own.text.contains("four steps\n\n## What to fix"))
    }

    @Test func aPieceTheNoteHasIsNeverThereTwice() throws {
        let taking = CopyTaking(note: copyNote, file: try file())
        #expect(taking.taking(2, at: .own) == nil, "it says that already")
        let inPlace = try #require(taking.taking(3, at: .own))
        #expect(inPlace.text == copyNote.replacingOccurrences(of: "Two pages of it", with: "Half a page"))
        let moved = try #require(taking.taking(3, at: .above(words: NotePieces(copyNote).pieces[0].words)))
        #expect(NotePieces(moved.text).pieces.map(\.heading) == ["How we tested", "Summary", "Findings, worst first", "What to fix"])
        #expect(!moved.text.contains("Two pages of it"))
    }

    @Test func whatThePersonWroteSinceStays() throws {
        // On another line of the piece: both.
        let added = copyNote.replacingOccurrences(of: "Two pages of it\n", with: "Two pages of it\n\nAsk Tom about the lab.\n")
        let both = try #require(CopyTaking(note: added, file: try file()).taking(3, at: .own))
        #expect(both.keptYours && both.text.contains("## How we tested\nHalf a page\n\nAsk Tom about the lab."))
        #expect(!both.text.contains("Two pages"))
        // On the same line: theirs whole, and the copy's below.
        let same = copyNote.replacingOccurrences(of: "Two pages of it", with: "Two pages, and Tom checked them")
        let kept = try #require(CopyTaking(note: same, file: try file()).taking(3, at: .own))
        #expect(kept.keptYours && kept.text.contains("Two pages, and Tom checked them\n\n## How we tested\nHalf a page"))
    }

    @Test func allOfItIsTheCopyWithThePersonsOwnWords() throws {
        let copied = try file()
        let all = try #require(CopyTaking(note: copyNote, file: copied).takingAll())
        #expect(!all.keptYours && NotePieces(all.text).pieces.map(\.words) == copied.changedPieces.pieces.map(\.words))
        #expect(all.text.hasPrefix(NotePieces(copyNote).head))
        #expect(CopyTaking(note: all.text, file: copied).takingAll() == nil)
        let more = copyNote.replacingOccurrences(of: "## What to fix", with: "## My own part\nWritten since\n\n## What to fix")
        let kept = try #require(CopyTaking(note: more, file: copied).takingAll())
        #expect(kept.keptYours && kept.text.contains("## My own part\nWritten since"))
        #expect(!kept.text.contains("Findings, worst first"), "that one was there when the copy was made")
    }

    /// Whatever is taken and whatever was typed meanwhile: every word of the
    /// person's that no copy knows is still there, and a piece never doubles.
    @Test func noWordOfThePersonsIsEverLost() throws {
        var random = Seeded(seed: 31)
        let copied = try file()
        for _ in 0..<400 {
            var now = copyNote, own: [String] = []
            for _ in 0..<Int.random(in: 1...5, using: &random) {
                if Bool.random(using: &random) {
                    let word = "mine\(own.count)", lines = now.components(separatedBy: "\n")
                    let at = Int.random(in: 5..<lines.count, using: &random)
                    now = (lines[..<at] + [Bool.random(using: &random) ? word : lines[at] + " " + word] + lines[(at + (Bool.random(using: &random) ? 0 : 1))...]).joined(separator: "\n")
                    own.append(word)
                }
                own.removeAll { !now.contains($0) }
                let taking = CopyTaking(note: now, file: copied), pieces = NotePieces(now).pieces
                let place: CopyPlace = pieces.isEmpty || Bool.random(using: &random) ? .own : .above(words: pieces[Int.random(in: 0..<pieces.count, using: &random)].words)
                let done = Int.random(in: 0..<6, using: &random) == 0 ? taking.takingAll() : taking.taking(Int.random(in: 0..<4, using: &random), at: place)
                guard let done else { continue }
                for word in own { #expect(done.text.contains(word), "\(word) in \(done.text)") }
                #expect(done.text.hasPrefix("---\nclient: Larkspur\nodd: [ kept,  as is ]\n---\n"))
                now = done.text
            }
        }
    }

    /// Each side alone would be cut at another level, and a piece of one would
    /// be only a part of one of the other.
    @Test func bothSidesAreCutAlike() throws {
        let nested = "# Larkspur report\n\n## Findings\nWhat we found\n\n### Guest Wi-Fi\nIt reaches the admin page\n\n### Admin page\nIt has its first password\n"
        let doubling = try file(nested, "## Summary\nAll of it in short\n\n## Findings\nTwo things we found\n\n### Guest Wi-Fi\nIt reaches the admin page\n\n### Admin page\nIt has its first password\n")
        let taking = CopyTaking(note: nested, file: doubling)
        #expect(taking.pieces.now.pieces.map(\.heading) == ["Findings", "Guest Wi-Fi", "Admin page"])
        #expect(taking.pieces.changed.pieces.map(\.heading) == ["Summary", "Findings", "Guest Wi-Fi", "Admin page"])
        #expect(taking.taking(1, at: .own)?.text == nested.replacingOccurrences(of: "What we found", with: "Two things we found"))

        let whole = nested + "\n## What to fix\nThe guest network first\n"
        let losing = try file(whole, "## Findings\nTwo things we found\n\n### Guest Wi-Fi\nIt reaches the admin page\n\n### Admin page\nIt has its first password\n\n### What to fix\nThe guest network first\n")
        #expect(CopyTaking(note: whole, file: losing).taking(0, at: .own)?.text == whole.replacingOccurrences(of: "What we found", with: "Two things we found"))

        // "By who fixes it": the same parts, under other headings.
        let sorted = "## Findings\nWhat we found\n\n### Guest Wi-Fi\nIt reaches the admin page\n\n### Admin page\nIt has its first password\n\n## What to fix\nAll of it\n"
        let fixer = try file(sorted, "## Tom\nThe network\n\n### Guest Wi-Fi\nTom splits it\n\n## Priya\nThe rest\n\n### Admin page\nPriya changes the password\n")
        #expect(CopyTaking(note: sorted, file: fixer).pieces.changed.pieces.map(\.heading) == ["Tom", "Guest Wi-Fi", "Priya", "Admin page"])
        #expect(CopyTaking(note: sorted, file: fixer).taking(1, at: .own)?.text == sorted.replacingOccurrences(of: "It reaches the admin page", with: "Tom splits it"))

        // One side has no headings at all.
        let plain = "Kickoff\n\nPriya and Tom start on Monday morning\n\nNobody owns the jump box in the office\n"
        let headed = try file(plain, "## Who\n\nPriya and Tom start on Monday morning\n\nNobody owns the jump box in the office yet\n")
        #expect(CopyTaking(note: plain, file: headed).taking(0, at: .own)?.text == plain.replacingOccurrences(of: "Priya", with: "## Who\n\nPriya"))
        // The level the person saw counts, whatever became of the note since.
        #expect(CopyTaking(note: plain, file: doubling, cut: 3).pieces.changed.pieces.count == 4)
    }

    /// Any headings at any levels, in any order: a piece that comes over takes
    /// the place of the note's own, and no other part is lost or there twice.
    @Test func noPartIsLostOrDoubledWhateverTheLevels() throws {
        var random = Seeded(seed: 7)
        func text(_ parts: [Int], _ word: String) -> String {
            "# Larkspur report\n\n" + parts.map { "\(String(repeating: "#", count: Int.random(in: 2...4, using: &random))) Part \($0)\n\(word)\($0) says what it says there\n" }.joined(separator: "\n")
        }
        for _ in 0..<300 {
            let count = Int.random(in: 2...7, using: &random), note = text(Array(0..<count), "old"), copied = try file(note, text((0...count).shuffled(using: &random), "new"))
            let taking = CopyTaking(note: note, file: copied), now = taking.pieces.now.pieces
            for index in taking.pieces.changed.pieces.indices {
                let at = Int.random(in: 0..<now.count, using: &random)
                let place: CopyPlace = [.own, .end, .above(words: now[at].words, near: at)][Int.random(in: 0..<3, using: &random)]
                let lines = try #require(taking.taking(index, at: place)).text.components(separatedBy: "\n")
                for part in 0..<count {
                    #expect(lines.count { $0.hasSuffix("# Part \(part)") } == 1 && lines.count { $0.hasPrefix("old\(part) ") || $0.hasPrefix("new\(part) ") } == 1, "part \(part) in \(lines)")
                }
            }
            let all = try #require(taking.takingAll()).text
            #expect(all.components(separatedBy: "\n").count { $0.contains("# Part ") } == count + 1 && !all.contains("old"))
        }
    }

    /// The AI saw it blacked out and was told to leave it out.
    @Test func aPasswordTheAINeverSawStays() throws {
        let secret = "password: Tr0ub4dor&3xyz"
        let note = "# Halden lab\n\n## Access\nThe box is in the rack by the door\n\(secret)\n\n## What to fix\nThe guest network\n\n## Old switch\nIn the basement\n\n```\npassword: hunter2-Again!\n```\n"
        let copied = try file(note, "## Access\nIn the rack by the door\n\n## What to fix\nThe guest network first\n")
        let taking = CopyTaking(note: note, file: copied), one = try #require(taking.taking(0, at: .own))
        #expect(one.keptHidden && !one.keptYours)
        #expect(one.text == note.replacingOccurrences(of: "The box is in the rack by the door\n\(secret)", with: "In the rack by the door\n\n\(secret)"))
        #expect(try #require(taking.taking(1, at: .own)).keptHidden == false)
        // Taken is taken.
        #expect(!CopyTaking(note: one.text, file: copied).changes(0))
        let moved = try #require(taking.taking(0, at: .end))
        #expect(moved.keptHidden && moved.text.hasSuffix("In the rack by the door\n\n\(secret)\n"))
        // All of it: also from the part the copy left out, with its heading.
        let all = try #require(taking.takingAll())
        #expect(all.keptHidden && all.text.contains("## Access\nIn the rack by the door\n\n\(secret)\n"))
        #expect(all.text.contains("## Old switch\n\n```\npassword: hunter2-Again!\n```") && !all.text.contains("basement"))
        #expect(CopyTaking(note: all.text, file: copied).takingAll() == nil)
        // The person wrote on in it meanwhile.
        let more = note.replacingOccurrences(of: secret, with: secret + "\nAsk Tom for the key")
        #expect(try #require(CopyTaking(note: more, file: copied).taking(0, at: .own)).text.contains(secret))
    }

    @Test func ofTwoThatSayTheSameItGoesToTheOnePointedAt() throws {
        let note = "Kickoff\n\nPriya starts\n\n---\n\nTom comes later\n\n---\n\nThe end\n"
        let taking = CopyTaking(note: note, file: try file(note, note + "\nWho owns the jump box?\n"))
        #expect(taking.taking(5, at: .above(words: "---", near: 3))?.text == note.replacingOccurrences(of: "later\n\n---", with: "later\n\nWho owns the jump box?\n\n---"))
        #expect(taking.taking(5, at: .above(words: "---", near: 1))?.text == note.replacingOccurrences(of: "starts\n\n---", with: "starts\n\nWho owns the jump box?\n\n---"))
    }

    @Test func aTakenPieceThePersonWroteOnInHasNothingMoreToGive() throws {
        let copied = try file(), taken = try #require(CopyTaking(note: copyNote, file: copied).taking(3, at: .own)).text
        #expect(CopyTaking(note: copyNote, file: copied).changes(3) && !CopyTaking(note: taken, file: copied).changes(3))
        // So few words that only the heading tells what it was.
        #expect(!CopyTaking(note: taken.replacingOccurrences(of: "Half a page", with: "Half a page or so"), file: copied).changes(3))
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }
}

@Suite struct CopyCommandTests {
    private struct Place {
        let workspace: Workspace
        let id: UUID
        let path: String
        var root: URL { workspace.vault.root }

        init(_ text: String = copyNote) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-copy-\(UUID().uuidString)", isDirectory: true)
            workspace = Workspace(vault: BaseVault(root: root))
            guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: text)) else { throw WorkspaceError.noSuchNote }
            try workspace.apply(.renameNote(.scratch, id: id, name: "Larkspur report"))
            self.id = id
            path = "Scratch/Larkspur report.md"
        }

        func close() { try? FileManager.default.removeItem(at: root) }

        func make(name: String = "Told as an attack", made: Date = Date(timeIntervalSince1970: 1_798_000_000)) throws -> NoteCopy {
            let copy = NoteCopy(name: name, ask: "Tell it", agent: "Claude Code", made: made, files: [try file(try #require(workspace.textForCopy(of: path)))])
            try workspace.apply(.copy(.keep(copy)))
            return copy
        }

        func text() throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

        /// Every file of the vault, hidden ones too.
        func hashes() throws -> [String: String] {
            var out: [String: String] = [:]
            let all = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in all where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                out[String(url.path.dropFirst(root.path.count))] = SHA256.hash(data: try Data(contentsOf: url)).description
            }
            return out
        }
    }

    /// The plan's proof (A17).
    @Test func throwACopyAwayAndEveryFileIsWhatItWas() throws {
        let place = try Place()
        defer { place.close() }
        try place.workspace.apply(.createProject(name: "Halden"))
        try Data([0, 1, 2]).write(to: place.workspace.vault.scratch.appendingPathComponent("photo.png"))
        let before = try place.hashes()
        let first = try place.make(), second = try place.make(name: "Half the length")
        let during = try place.hashes().filter { !$0.key.contains("/.context/copies/") }
        #expect(during == before, "making a copy touches no other file")
        #expect(place.workspace.copies().map(\.id).sorted() == [first.id, second.id].sorted())
        try place.workspace.apply(.copy(.throwAway(ids: [first.id, second.id])))
        #expect(try place.hashes() == before)
        #expect(place.workspace.copies().isEmpty)
    }

    @Test func aTakenPieceIsInTheFileAndPutBackByteForByte() throws {
        let windows = copyNote.replacingOccurrences(of: "\n", with: "\r\n")
        for text in [copyNote, windows] {
            let place = try Place(text)
            defer { place.close() }
            let before = try Data(contentsOf: place.root.appendingPathComponent(place.path)), copy = try place.make()
            guard case .taken(let done) = try place.workspace.apply(.copy(.take(copy: copy.id, path: place.path, piece: 1, at: .end))) else { throw CopyError.noSuchCopy }
            #expect(try place.text().contains("Each finding, at the step it matters"))
            #expect(try place.text().contains("\r\n") == (text == windows))
            #expect(!done.keptYours)
            guard case .taken(let back) = try place.workspace.apply(.copy(.putBack(done))) else { throw CopyError.noSuchCopy }
            #expect(try Data(contentsOf: place.root.appendingPathComponent(place.path)) == before)
            // And again: a redo.
            try place.workspace.apply(.copy(.putBack(back)))
            #expect(try LineEndings.plain(place.text()) == done.after)
        }
    }

    @Test func typingThatIsNotSavedYetCounts() throws {
        let place = try Place()
        defer { place.close() }
        let copy = try place.make()
        let typed = copyNote.replacingOccurrences(of: "What we tested and when", with: "What we tested and when, and with whom")
        try place.workspace.apply(.stageText(.scratch, id: place.id, text: typed))
        guard case .taken(let done) = try place.workspace.apply(.copy(.takeAll(copy: copy.id, path: place.path))) else { throw CopyError.noSuchCopy }
        #expect(try done.keptYours && place.text().contains("and with whom"))
        // Typed over since: nothing is taken back.
        let over = done.after.replacingOccurrences(of: "in four steps", with: "in four steps, says Tom")
        try place.workspace.apply(.setText(.scratch, id: place.id, text: over))
        #expect(throws: WorkspaceError.changedSince) { try place.workspace.apply(.copy(.putBack(done))) }
        #expect(try place.text() == over)
    }

    @Test func aNoteInNoPadAndADocumentWorkToo() throws {
        let place = try Place()
        defer { place.close() }
        try place.workspace.apply(.createProject(name: "Halden"))
        for path in ["Work/Report.md", "Projects/Halden/docs/Report.md"] {
            let url = place.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(copyNote.utf8).write(to: url)
            let copy = NoteCopy(name: "x", ask: "x", agent: "x", made: Date(), files: [try file(path: path)])
            try place.workspace.apply(.copy(.keep(copy)))
            try place.workspace.apply(.copy(.take(copy: copy.id, path: path, piece: 0, at: .own)))
            #expect(try String(contentsOf: url, encoding: .utf8).contains("One evening on the guest Wi-Fi"))
        }
    }

    @Test func aCopyFollowsItsNoteToAnotherName() throws {
        let place = try Place()
        defer { place.close() }
        let copy = try place.make()
        try place.workspace.apply(.renameNote(.scratch, id: place.id, name: "Final report"))
        let there = try #require(place.workspace.copies().first)
        #expect(there.id == copy.id && there.files.map(\.path) == ["Scratch/Final report.md"])
        try place.workspace.apply(.copy(.take(copy: copy.id, path: "Scratch/Final report.md", piece: 0, at: .own)))
    }

    @Test func oneThatWasTamperedWithIsNotUsed() throws {
        let place = try Place()
        defer { place.close() }
        let copy = try place.make(), folder = place.workspace.vault.state.appendingPathComponent("copies"), url = folder.appendingPathComponent(copy.id + ".json")
        let good = try String(contentsOf: url, encoding: .utf8)
        #expect(good.contains(copy.files[0].base) && copy.files[0].base.count == 64)
        for (find, replace) in [("What we tested", "What they tested"), ("Larkspur report.md", ".hidden.md"), ("Scratch", "Clipboard"), ("Scratch", "..")] {
            try Data(good.replacingOccurrences(of: find, with: replace).utf8).write(to: url)
            #expect(place.workspace.copies().isEmpty, "\(find) → \(replace)")
            #expect(throws: CopyError.noSuchCopy) { try place.workspace.apply(.copy(.takeAll(copy: copy.id, path: place.path))) }
            #expect(FileManager.default.fileExists(atPath: url.path), "it is left for the person")
        }
        #expect(throws: CopyError.noSuchCopy) { try place.workspace.apply(.copy(.throwAway(ids: ["../index"]))) }
        // A note, but not for a copy.
        #expect(place.workspace.textForCopy(of: "Clipboard/x.md") == nil && place.workspace.textForCopy(of: ".context/copies/x.md") == nil)
    }

    @Test func afterFourteenDaysItIsOldUntilItIsKept() throws {
        let made = Date(timeIntervalSince1970: 1_798_000_000), day: TimeInterval = 86_400
        var copy = NoteCopy(name: "x", ask: "x", agent: "x", made: made, files: [try file()])
        #expect(!copy.isOld(at: made + 14 * day) && copy.isOld(at: made + 14 * day + 1))
        copy.kept = made + 20 * day
        #expect(!copy.isOld(at: made + 30 * day) && copy.isOld(at: made + 35 * day))
    }
}
