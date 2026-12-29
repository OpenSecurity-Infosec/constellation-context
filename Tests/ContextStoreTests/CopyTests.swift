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

    /// The same in plain words, and where the name of it is in the line above.
    @Test func aPasswordInPlainWordsStaysToo() throws {
        let said = "The wifi password is sunflower.", asked = "What's the alarm code?\n4417"
        let note = "# Halden lab\n\n## Access\nThe box is in the rack by the door\n\(said)\n\n## Alarm\nIt is loud\n\(asked)\n\n## What to fix\nThe guest network\n"
        let copied = try file(note, "## Access\nIn the rack by the door\n\n## Alarm\nVery loud\n\n## What to fix\nThe guest network first\n")
        let one = try #require(CopyTaking(note: note, file: copied).taking(0, at: .own))
        #expect(one.keptHidden && one.text.contains("In the rack by the door\n\n\(said)\n") && one.text.contains(asked))
        let all = try #require(CopyTaking(note: note, file: copied).takingAll())
        #expect(all.keptHidden && all.text.contains(said) && all.text.contains("4417") && all.text.contains("The guest network first") && !all.text.contains(BlackOut.mark))
    }

    /// A later copy is made from the note with the person's words in it.
    @Test func whatWasWrittenBetweenTwoCopiesStays() throws {
        let first = try file()
        let now = copyNote.replacingOccurrences(of: "What we tested and when", with: "What we tested and when, and my own words")
            .replacingOccurrences(of: "## What to fix", with: "## My part\nWritten this morning\n\n## What to fix")
        let second = try file(now, "## Summary\nTested, and my own words too\n\n## My part\nThis morning\n\n## What to fix\nTwo things for Tom\n")
        let taking = CopyTaking(note: now, file: first, others: [second]), all = try #require(taking.takingAll())
        #expect(all.keptYours && all.text.contains("and my own words") && all.text.contains("## My part\nWritten this morning"))
        #expect(!all.text.contains("Findings, worst first"))
        // What the second AI made of them holds them too.
        let taken = try #require(CopyTaking(note: now, file: second, others: [first]).takingAll()).text
        let both = try #require(CopyTaking(note: taken, file: first, others: [second]).takingAll()).text
        #expect(both.contains("Tested, and my own words too") && both.contains("## My part\nThis morning"))
        // But not what it made of words that were there all along.
        #expect(!both.contains("Two things for Tom"))
        // A copy of the same text has nothing of the person's.
        let twin = try file(copyNote, "## Summary\nTested in January\n"), other = try #require(CopyTaking(note: copyNote, file: twin).taking(0, at: .own)).text
        #expect(try #require(CopyTaking(note: other, file: first, others: [twin]).takingAll()).text == CopyTaking(note: copyNote, file: first).takingAll()?.text)
    }

    /// Whatever stays of a password stays readable as one, so that the next
    /// question sends it blacked out too.
    @Test(arguments: [
        "| Name | Password |\n| --- | --- |\n| guest | none |\n| admin | Tr0ub4dor&3xyz |",
        "| Name | Passwort |\n|---|---|\n| admin | Tr0ub4dor&3xyz |\n| root | Tr0ub4dor&4xyz |",
        "Password:\nTr0ub4:dor&3xyz", "Password:\nTr0ub4=dor&3xyz", "Password:\n\nTr0ub4dor&3xyz", "**Password:**\n\nTr0ub4dor&3xyz", "Password\n\nTr0ub4dor&3xyz",
        "name: DB_PASSWORD\nvalue: Tr0ub4dor&3xyz", "name,password\nguest,\nadmin,Tr0ub4dor&3xyz", "```\nuser: admin\npassword: Tr0ub4dor&3xyz\n```", "The box. password: Tr0ub4dor&3xyz",
    ]) func whatGivesAPasswordAwayStaysWithIt(_ secret: String) throws {
        func isSafe(_ text: String) -> Bool { !BlackOut.cover(text).text.contains("dor&") }
        let headed = "# Halden lab\n\n## Access\nThe box is in the rack by the door\n\n\(secret)\n\nAsk Priya\n\n## What to fix\nThe guest network\n"
        let plain = "Halden lab\n\nThe box is in the rack by the door\n\n\(secret)\n\nAsk Priya for the key to the room\n"
        let replies = [
            (headed, "## Access\nIn the rack by the door\n\n## What to fix\nThe guest network first\n"), (headed, "## What to fix\nThe guest network first\n"),
            (plain, "The box is in the rack at the door\n\nPriya has the key to the room\n"), (plain, "One new thing for Tom\n\nAsk Priya for the key to the room\n"),
            (plain, "The box is in the rack at the door\n\n\(secret.split(separator: "\n")[0])\n\nAsk Priya for the key to the room\n"),
        ]
        for (note, reply) in replies {
            #expect(isSafe(note), "or else this shows nothing")
            let copied = try file(note, reply), taking = CopyTaking(note: note, file: copied)
            var results = [taking.takingAll()]
            for index in taking.pieces.changed.pieces.indices {
                results += [.own, .end].map { taking.taking(index, at: $0) }
                results += taking.pieces.now.pieces.enumerated().map { taking.taking(index, at: .above(words: $1.words, near: $0)) }
            }
            for result in results.compactMap({ $0 }) {
                #expect(isSafe(result.text) && result.text.components(separatedBy: "\n").contains { $0.contains("dor&3xyz") }, "\(result.text)")
                // And from there on.
                let next = CopyTaking(note: result.text, file: copied)
                if let all = next.takingAll() { #expect(isSafe(all.text) && all.text.contains("dor&3xyz"), "\(all.text)") }
            }
        }
    }

    @Test func aRowStaysWithTheNamesOfItsColumns() throws {
        let note = "# Halden lab\n\n## Access\nIn the rack\n\n| Name | Password |\n| --- | --- |\n| guest | none |\n| admin | Tr0ub4dor&3xyz |\n\n## What to fix\nThe guest network\n"
        let copied = try file(note, "## Access\nBy the door\n\n## What to fix\nThe guest network\n"), one = try #require(CopyTaking(note: note, file: copied).taking(0, at: .own))
        #expect(one.keptHidden && one.text.contains("## Access\nBy the door\n\n| Name | Password |\n| --- | --- |\n| admin | Tr0ub4dor&3xyz |\n\n## What"))
        #expect(!CopyTaking(note: one.text, file: copied).changes(0))
    }

    /// Text above the first heading would be read as part of a piece above it.
    @Test func anOpeningStaysAboveWhatIsPutAtTheTop() throws {
        let intro = "Priya asked for this in January, after the switch in the office had failed twice in a week."
        let note = "# Larkspur report\n\n\(intro)\n\n## Summary\nWhat we tested\n"
        let copied = try file(note, "\(intro)\n\n## One evening\nFour steps\n\n## Summary\nWhat we tested\n"), taking = CopyTaking(note: note, file: copied)
        let top = try #require(taking.taking(1, at: .above(words: intro)))
        #expect(top.text == note.replacingOccurrences(of: "## Summary", with: "## One evening\nFour steps\n\n## Summary"))
        #expect(CopyTaking(note: top.text, file: copied).takingAll() == nil)
        // The person's own heading above it: the opening is part of that now.
        let under = note.replacingOccurrences(of: intro, with: "## One evening\nFour steps\n\n" + intro), again = CopyTaking(note: under, file: copied)
        #expect(!again.changes(1))
        #expect(again.takingAll() == nil, "it has all of it, and none of it goes in twice")
        // One that moves goes no further down than the first heading.
        let moved = CopyTaking(note: note, file: try file(note, "\(intro) Tom did it.\n\n## Summary\nWhat we tested\n"))
        #expect(try #require(moved.taking(0, at: .end)).text == note.replacingOccurrences(of: intro, with: intro + " Tom did it."))
    }

    /// The copy and what it was made from have the same words.
    @Test func aTakenPieceThatDiffersInAMarkIsNotPutInTwice() throws {
        let note = "# Larkspur report\n\n## Summary\nWhat we tested, and when\nIn January\n\n### Notes\nThe lab is on the first floor\n"
        let copied = try file(note, "## Summary\nWhat we tested and when\nIn January\n\n## Notes\nThe lab is on the first floor\n")
        let all = try #require(CopyTaking(note: note, file: copied).takingAll()).text
        for (find, replace) in [("tested and when", "tested and when, Tom"), ("In January", "In January, Tom"), ("first floor", "first floor, Tom")] {
            let taking = CopyTaking(note: all.replacingOccurrences(of: find, with: replace), file: copied)
            #expect(!taking.changes(0) && !taking.changes(1) && taking.takingAll() == nil, "\(find)")
        }
    }

    @Test func ofTwoWithTheSameHeadingTheWordsTellWhichItIs() throws {
        let note = "# Week\n\n## Monday\nIn the office\n\n## Notes\nThe badge reader is open to everyone\n\n## Tuesday\nIn the lab\n\n## Notes\nPriya wants the switch report before Friday noon\n"
        let less = "## Monday\nIn the office\n\n## Tuesday\nIn the lab\n\n## Notes\nThe switch report goes to Priya before Friday noon\n"
        let one = try #require(CopyTaking(note: note, file: try file(note, less)).taking(2, at: .own)).text
        #expect(one == note.replacingOccurrences(of: "Priya wants the switch report before", with: "The switch report goes to Priya before"))
        // The two days change places.
        let swapped = "## Tuesday\nIn the lab\n\n## Notes\nThe switch report goes to Priya before Friday noon\n\n## Monday\nIn the office\n\n## Notes\nAnyone can open the badge reader\n"
        let taking = CopyTaking(note: note, file: try file(note, swapped))
        #expect(taking.match.mine == [2, 3, 0, 1])
        // In quite other words, the heading above tells.
        let other = "## Tuesday\nIn the lab\n\n## Notes\nWrite it up\n\n## Monday\nIn the office\n\n## Notes\nLock doors\n"
        #expect(CopyTaking(note: note, file: try file(note, other)).match.mine == [2, 3, 0, 1])
        // Nothing tells: it is a new one, and no other goes for it.
        let lone = CopyTaking(note: note, file: try file(note, "## Notes\nWrite it up\n"))
        #expect(lone.match.mine == [nil])
        #expect(try #require(lone.taking(0, at: .end)).text == note + "\n## Notes\nWrite it up\n")
        // All alike but for their order.
        let same = "# T\n\n## Notes\none\n\n## Notes\ntwo\n"
        #expect(CopyTaking(note: same, file: try file(same, "## Notes\nuno\n\n## Notes\ndue\n")).match.mine == [0, 1])
    }

    @Test func aPartThatMovedUnderAnotherHeadingIsNotLost() throws {
        let note = "# Larkspur report\n\n## Findings\nWhat we found\n\n### Guest Wi-Fi\nIt reaches the admin page\n\n### Admin page\nIt has its first password\n\n## The end\nThanks\n"
        let copied = try file(note, "## Wireless\nIt reaches the admin page\n\n## Findings\nOne thing\n\n### Admin page\nIt has its first password\n\n## The end\nThanks\n")
        let taking = CopyTaking(note: note, file: copied)
        #expect(taking.pieces.changed.pieces[1].heading == "Findings")
        #expect(try #require(taking.taking(1, at: .own)).text == note.replacingOccurrences(of: "What we found", with: "One thing"))
    }

    /// Two copies, headings that are there twice, an opening and a password:
    /// typing and taking in any order loses nothing of the person's, puts
    /// nothing in twice and leaves no password for an AI to read.
    @Test func anyOrderOfTwoCopiesAndTypingIsSafe() throws {
        var random = Seeded(seed: 53)
        let secrets = ["password: Tr0ub4dor&3xyz", "| Name | Password |\n| --- | --- |\n| admin | Tr0ub4dor&3xyz |", "Password:\n\nTr0ub4:dor&3xyz", "name: DB_PASSWORD\nvalue: Tr0ub4dor&3xyz"]
        for round in 0..<250 {
            let isPlain = round % 4 == 0, hash = isPlain ? "" : "## ", secret = secrets[round % secrets.count]
            let start = "# Halden lab\n\nPriya asked for all of this in January, after the switch had failed.\n\n\(hash)Access\nThe rack is by the door\n\n\(secret)\n\n\(hash)Notes\nThe badge reader is open to everyone\n\n\(hash)Tuesday\nIn the lab with Tom\n\n\(hash)Notes\nThe switch report has to be there on Friday\n"
            /// Some pieces left out, some in other words, in another order.
            func reply(_ now: String, _ mark: String) -> String {
                var left = NotePieces(now).pieces.filter { !$0.text.contains("dor&") || Bool.random(using: &random) }.map { piece -> String in
                    var lines = piece.words.components(separatedBy: "\n").filter { !$0.contains("dor&") }
                    if Int.random(in: 0..<3, using: &random) > 0, let last = lines.indices.last { lines[last] += " \(mark)\(Int.random(in: 0..<9, using: &random))" }
                    return lines.joined(separator: "\n")
                }
                if left.count > 2, Bool.random(using: &random) { left.remove(at: Int.random(in: 0..<left.count, using: &random)) }
                if Bool.random(using: &random) { left.insert("\(hash)New \(mark)\nFour steps for \(mark)", at: Int.random(in: 0...left.count, using: &random)) }
                if Bool.random(using: &random), left.count > 1 { left.swapAt(left.count - 1, left.count - 2) }
                return left.joined(separator: "\n\n")
            }
            var now = start, own: [String] = [], copies = [try file(start, reply(start, "north"))]
            for step in 0..<6 {
                if Bool.random(using: &random) {
                    let word = "mine\(own.count)x", lines = now.components(separatedBy: "\n"), at = Int.random(in: 2..<lines.count, using: &random)
                    if !lines[at].contains("dor&"), !lines[at].contains("|"), !lines[at].lowercased().contains("password") {
                        now = (lines[..<at] + [lines[at].isEmpty ? "\n\(word)\n" : lines[at] + " " + word] + lines[(at + 1)...]).joined(separator: "\n")
                        own.append(word)
                    }
                }
                if step == 2 { copies.insert(try file(now, reply(now, "south")), at: 0) }
                let pick = Int.random(in: 0..<copies.count, using: &random), others = copies.enumerated().filter { $0.offset != pick }.map(\.element)
                let taking = CopyTaking(note: now, file: copies[pick], others: others), theirs = taking.pieces.changed.pieces
                let index = Int.random(in: 0..<theirs.count, using: &random), place: CopyPlace = [.own, .end, .above(words: taking.pieces.now.pieces[0].words)][Int.random(in: 0..<3, using: &random)]
                let isAll = Int.random(in: 0..<4, using: &random) == 0
                guard let done = isAll ? taking.takingAll() : taking.taking(index, at: place) else { continue }
                // A line the second copy left out or that stood in a piece it took over may go only when it was in that copy.
                let mayGo = pick < copies.count - 1 ? Set(own.filter { copies[pick].original.contains($0) }) : []
                for word in own where !mayGo.contains(word) { #expect(done.text.contains(word), "round \(round): \(word) of\n\(now)\nis not in\n\(done.text)") }
                own.removeAll { !done.text.contains($0) }
                // Typing may have parted it from its label: then every AI reads it anyway.
                if now.contains("dor&"), !BlackOut.cover(now).text.contains("dor&") {
                    #expect(done.text.contains("dor&3xyz") && !BlackOut.cover(done.text).text.contains("dor&"), "round \(round):\n\(now)\nbecame\n\(done.text)")
                }
                let new = theirs.filter { $0.words.hasPrefix("## New") }
                for piece in new { #expect(done.text.components(separatedBy: "\n").count { $0 == piece.words.prefix { $0 != "\n" } } <= 1, "round \(round):\n\(done.text)") }
                now = done.text
            }
        }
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

    /// Whichever line ends in another way than the rest.
    @Test func undoGivesTheSameBytesBack() throws {
        let lines = copyNote.components(separatedBy: "\n"), top = NotePieces(copyNote).pieces[0].words
        for odd in 5..<(lines.count - 1) {
            let place = try Place(lines.enumerated().map { $1 + ($0 == lines.count - 1 ? "" : $0 == odd || $0 == odd + 1 ? "\n" : "\r\n") }.joined())
            defer { place.close() }
            func bytes() throws -> Data { try Data(contentsOf: place.root.appendingPathComponent(place.path)) }
            func taken(_ command: CopyCommand) throws -> CopyTaken {
                guard case .taken(let done) = try place.workspace.apply(.copy(command)) else { throw CopyError.noSuchCopy }
                return done
            }
            let copy = try place.make(), before = try bytes()
            #expect(before.contains(13) && before.count { $0 == 13 } < before.count { $0 == 10 })
            for command in [CopyCommand.takeAll(copy: copy.id, path: place.path), .take(copy: copy.id, path: place.path, piece: 3, at: .above(words: top))] {
                let done = try taken(command), after = try bytes(), back = try taken(.putBack(done))
                #expect(try bytes() == before, "line \(odd)")
                let again = try taken(.putBack(back))
                #expect(try bytes() == after, "line \(odd)")
                _ = try taken(.putBack(again))
                #expect(try bytes() == before, "line \(odd)")
            }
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
