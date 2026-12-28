import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What must hold for the person whatever is taken from a copy, first in small
/// cases that once went wrong, then over random notes, copies and typing.
@Suite struct CopyRuleTests {
    private func file(_ note: String, _ reply: String) throws -> CopiedFile {
        CopiedFile(path: "Scratch/a.md", original: note, changed: try #require(NotePieces(note).rewritten(reply)))
    }

    private func one(_ note: String, _ file: CopiedFile, _ piece: Int = 0, others: [CopiedFile] = []) -> String? { CopyTaking(note: note, file: file, others: others).taking(piece, at: .own)?.text }
    private func all(_ note: String, _ file: CopiedFile, others: [CopiedFile] = []) -> String? { CopyTaking(note: note, file: file, others: others).takingAll()?.text }

    @Test func anotherPartWithTheSameHeadingStays() throws {
        let gone = "## Notes\nThe badge reader is open to everyone\n\n"
        let note = "# Week\n\n\(gone)## Costs\nTwo new switches\n\n## Notes\nPriya wants the report on Friday\n"
        let copied = try file(note, "## Notes\nAnyone can open the badge reader\n\n## Costs\nTwo new switches\n\n## The report\nPriya wants the report on Friday\n")
        let text = try #require(one(note.replacingOccurrences(of: gone, with: ""), copied))
        #expect(text.contains("Priya wants the report on Friday") && text.contains("Anyone can open the badge reader"))
    }

    /// Joined line by line, the copy's line would stand below the text that
    /// was code, or the person's outside of it.
    @Test func noLineGoesInOrOutOfACodeBlock() throws {
        let note = "# Halden lab\n\n## Setup\nFirst this\n\n```\nrun the scan\n```\n\nThen this\n"
        let copied = try file(note, "## Setup\nFirst this\n\n```\nrun the scan\nrun the report\n```\n\nThen this\n")
        let text = try #require(one(note.replacingOccurrences(of: "```\n", with: ""), copied))
        #expect(text.contains("First this\n\nrun the scan\n\nThen this") && text.contains("```\nrun the scan\nrun the report\n```"))
    }

    @Test func wordsTypedNextToAPasswordAreThereOnce() throws {
        let note = "# Halden lab\n\n## Access\nThe box is in the rack\n\n```\npassword=Tr0ub4dor&3xyz\nuser=admin\n```\n"
        let copied = try file(note, "## Access\nThe box is in the rack by the door\n\n```\nuser=admin\n```\n")
        let text = try #require(one(note.replacingOccurrences(of: "user=admin\n", with: "user=admin\nport=2222\n"), copied))
        #expect(text.components(separatedBy: "port=2222").count == 2 && text.contains("dor&3xyz") && text.contains("by the door"))
    }

    /// Without its label nothing covers it any more, but the AI never saw it.
    @Test func aPasswordThatLostItsLabelStays() throws {
        let names = "| Name | Password |\n| --- | --- |\n"
        let note = "# Halden lab\n\n## Access\nThe box is in the rack\n\n\(names)| admin | Tr0ub4dor&3xyz |\n\n## What to fix\nThe guest network\n"
        let copied = try file(note, "## Access\nThe box is in the rack\n\n\(names)\n## What to fix\nThe guest network first\n"), now = note.replacingOccurrences(of: names, with: "")
        #expect(one(now, copied)?.contains("dor&3xyz") != false)
        #expect(try #require(all(now, copied)).contains("dor&3xyz"))
    }

    /// A later AI put two parts in one, and the first copy's version of one of
    /// them goes in its place.
    @Test func aPartThatALaterCopyPutInAnotherStays() throws {
        let note = "# Larkspur report\n\n## Summary\nWhat we tested and when\nIn January\n\n## Costs\nTwo switches\n", first = try file(note, "## Summary\nTested in January\n\n## Costs\nTwo switches\n")
        // Typed after the first copy was made.
        let now = note.replacingOccurrences(of: "## Costs", with: "## My part\nAsk Tom about the lab\n\n## Costs")
        let second = try file(now, "## Summary\nWhat we tested and when\nAsk Tom about the lab\n\n## Costs\nTwo switches\n"), taken = try #require(all(now, second, others: [first]))
        #expect(try #require(one(taken, first, others: [second])).contains("Ask Tom about the lab"))
        #expect(try #require(all(taken, first, others: [second])).contains("Ask Tom about the lab"))
        // There all along.
        let third = try file(note, "## Summary\nWhat we tested and when\nTwo switches\n"), short = try #require(all(note, third, others: [first]))
        #expect(try #require(one(short, first, others: [third])).contains("Two switches"))
    }

    @Test func whatWentInBesideThePersonsWordsDoesNotGoInAgain() throws {
        let note = "# Larkspur report\n\nPriya asked for this in January\n\n## Summary\nWhat we tested\n", copied = try file(note, "Written for Priya\n\n## Summary\nWhat we tested\n")
        for now in [note.replacingOccurrences(of: "Priya asked for this in January", with: "Tom wanted it first"), note.replacingOccurrences(of: "January", with: "January\n\nTom wanted it first")] {
            let text = try #require(one(now, copied)), next = CopyTaking(note: text, file: copied)
            #expect(text.contains("Tom wanted it first") && text.contains("Written for Priya"))
            #expect(next.taking(0, at: .own) == nil && !next.changes(0) && next.takingAll() == nil)
        }
    }

    @Test func aLineTypedOnceMoreIsThePersons() throws {
        let note = "Kickoff\n\nPriya and Tom start on Monday\n\nAsk Tom\n\nNobody owns the jump box\n", copied = try file(note, "Priya and Tom start on Monday\n\nNobody owns the jump box\n")
        #expect(try #require(all(note, copied)).contains("Ask Tom") == false)
        #expect(try #require(all(note + "\nAsk Tom\n", copied)).components(separatedBy: "Ask Tom").count == 2)
    }

    /// The copy has the line in another piece, where the person took it out.
    @Test func allOfItLeavesNoLineOutThatTheCopyHas() throws {
        let note = "# Larkspur report\n\n## Summary\nWhat we did\n\n## Access\nIn the rack by the door\n\n## Costs\nTwo switches\n"
        let copied = try file(note, "## Summary\nPriya tested every switch during January\nIn the rack by the door\n\n## Costs\nTwo switches\n")
        let now = try #require(one(note, copied)).replacingOccurrences(of: "January\nIn the rack by the door", with: "January")
        #expect((all(now, copied) ?? now).contains("In the rack by the door"))
    }

    @Test func aPieceThatOnlyLooksLikeOneCanStillBeTaken() throws {
        let note = "# Larkspur report\n\n## Summary\nThe guest network is open to everyone in the office\n\n## Costs\nTwo switches\n"
        let copied = try file(note, "## Summary\nShort\n\n## Risk\nThe guest network is open to everyone in the office, and that is new\n\n## Costs\nTwo switches\n")
        #expect(try #require(one(note.replacingOccurrences(of: "## Summary", with: "## Risk"), copied, 1)).contains("and that is new"))
    }

    @Test func aRuleOrACodeBlockOnTheFirstLineIsNoTitle() throws {
        let code = "```\nrun the scan\n```\n\nThen write the report for Larkspur\n"
        #expect(try file(code, "First of all\n\n" + code).changed == "First of all\n\n" + code)
        let note = "## One\nA first part\n\n## Two\nA second part\n", ruled = try file(note, "---\n\n## One\nThe first part\n\n---\n\n## Two\nThe second part\n")
        let text = try #require(all(note, ruled))
        #expect(text.contains("The first part") && MarkdownDocument(parsing: text).header == nil)
        #expect(try file(note, "---\nclient: Halden\n---\n\n## One\nThe first part\n").changed == "## One\nThe first part\n")
    }

    // MARK: - Any note, any copy, any typing

    /// The reader, the copies and the rules here know nothing of how the pieces
    /// are matched. A longer walk with the same rules found the cases above.
    @Test(arguments: 1...8) func theRulesHoldWhateverIsTaken(_ seed: Int) throws {
        var maker = Maker(state: UInt64(seed) &* 0x5851_F42D_4C95_7F2D)
        for _ in 0..<30 {
            var note = maker.note(), files: [CopiedFile] = [], past: [String] = []
            for step in 0..<6 {
                for _ in 0..<maker.below(3) { note = maker.typed(in: note) }
                if step == 0 || files.count < 3 && maker.below(5) == 0, let changed = NotePieces(note).rewritten(maker.reply(to: note)) {
                    files.insert(CopiedFile(path: "Scratch/a.md", original: note, changed: changed), at: 0)
                }
                if maker.below(7) == 0, let before = past.popLast() { note = before }
                guard !files.isEmpty else { break }
                let pick = maker.below(files.count), file = files[pick], others = files.indices.filter { $0 != pick }.map { files[$0] }
                let taking = CopyTaking(note: note, file: file, others: others), theirs = taking.pieces.changed.pieces
                let piece = maker.below(4) == 0 || theirs.isEmpty ? nil : maker.below(theirs.count)
                guard let done = piece.map({ taking.taking($0, at: maker.below(4) == 0 ? .end : .own) }) ?? taking.takingAll() else { continue }
                let next = CopyTaking(note: done.text, file: file, others: others)
                let again = (piece == nil ? next.takingAll() : next.pieces.cut == taking.pieces.cut ? piece.flatMap { next.taking($0, at: .own) } : nil)?.text
                let broken = Self.broken(note, done, again, file, others, piece: piece.map { theirs[$0].text })
                #expect(broken.isEmpty, "\(broken)\n--- original\n\(file.original)\n--- copy\n\(file.changed)\n--- note, piece \(piece.map(String.init) ?? "all")\n\(note)\n--- became\n\(done.text)")
                past.append(note)
                note = done.text
            }
        }
    }

    private static func broken(_ note: String, _ done: CopyTaking.Result, _ again: String?, _ file: CopiedFile, _ others: [CopiedFile], piece: String?) -> [String] {
        let was = counts(note), now = counts(done.text), old = counts(file.original), new = counts(piece ?? file.changed), code = Self.code(note), codeNow = Self.code(done.text)
        var out: [String] = []
        for (line, count) in was {
            // `typed12` is the person's, and each is there once.
            let isNew = line.contains("typed") && old[line] == nil
            if isNew, now[line] == nil, !others.contains(where: { $0.changed.contains(line) }) { out.append("lost: \(line)") }
            if isNew, now[line] ?? 0 > count, new[line] == nil { out.append("typed once, there twice: \(line)") }
            if new[line] != nil, now[line] == nil, piece != nil { out.append("in the note and in the piece, and gone: \(line)") }
            if isNew, now[line] != nil, code.isWhole, codeNow.isWhole, code.lines.contains(line) != codeNow.lines.contains(line) { out.append("in or out of code: \(line)") }
        }
        for word in words(note, "typed") where !file.original.contains(word) && !done.text.contains(word) { out.append("lost: \(word)") }
        for (line, count) in now where count > (was[line] ?? 0) + (new[line] ?? 0) { out.append("from nowhere: \(line)") }
        if piece == nil, !done.keptYours, !done.keptHidden { for (line, count) in now where line.count > 25 && count > max(was[line] ?? 0, new[line] ?? 0) { out.append("twice: \(line)") } }
        if code.isWhole, Self.code(file.original).isWhole, Self.code(file.changed).isWhole, !codeNow.isWhole { out.append("a code block is broken") }
        if done.keptYours, note == file.original { out.append("says the person changed it") }
        let covered = BlackOut.cover(note).text, coveredNow = BlackOut.cover(done.text).text, sent = BlackOut.cover(file.original).text
        for secret in words(note, "Kx9-") where !sent.contains(secret) {
            if !done.text.contains(secret) { out.append("password lost") }
            if !covered.contains(secret), coveredNow.contains(secret) { out.append("password in the open") }
        }
        if let again { for (line, count) in counts(again) where line.contains("typed") && count > now[line] ?? 0 && new[line] == nil { out.append("typed line twice after taking again") } }
        if piece == nil, note == file.original, covered == note, done.text.filter({ !$0.isWhitespace }) != file.changed.filter({ !$0.isWhitespace }) { out.append("all of it is not the copy") }
        return out
    }

    private static func counts(_ text: String) -> [String: Int] {
        Dictionary(text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { ($0, 1) }, uniquingKeysWith: +)
    }

    private static func words(_ text: String, _ start: String) -> Set<String> {
        Set(text.split { $0 == " " || $0 == "\n" || $0 == "=" || $0 == "|" }.filter { $0.hasPrefix(start) }.map(String.init))
    }

    private static func code(_ text: String) -> (lines: Set<String>, isWhole: Bool) {
        var isIn = false, out: Set<String> = []
        for line in text.components(separatedBy: "\n") { if line.hasPrefix("```") { isIn.toggle() } else if isIn { out.insert(line.trimmingCharacters(in: .whitespaces)) } }
        return (out, !isIn)
    }

    /// Notes, what an AI makes of them, and what the person types meanwhile.
    private struct Maker {
        var state: UInt64
        var count = 0

        mutating func below(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(1, limit)))
        }

        mutating func pick<T>(_ all: [T]) -> T { all[below(all.count)] }

        mutating func words(_ count: Int) -> String {
            let all = ["report", "firewall", "Rechnung", "Übergabe", "the", "of", "und", "server", "backup", "Larkspur", "Halden", "Tom", "week", "Schlüssel", "office", "door", "list", "price", "nicht", "open", "late", "checked", "größer", "switch", "for", "battery", "draft", "Woche"]
            return (0..<count).map { _ in pick(all) }.joined(separator: " ")
        }

        mutating func block() -> [String] {
            switch below(9) {
            case 0, 1, 2: (0...below(3)).map { _ in words(4 + below(8)) + "." }
            case 3: (0...below(3)).map { _ in "- " + words(3 + below(6)) }
            case 4: ["| Item | Price |", "| --- | --- |", "| \(words(2)) | \(below(900)) |"]
            case 5: ["```sh", "# \(words(3))", "", "## not a heading", "run \(words(2))", "```"]
            case 6: ["> \(words(6))", "See [[\(words(2))]]"]
            case 7: [pick(["Password: Kx9-\(below(9000))!hTrwQz", "Password:\nKx9-\(below(9000))!hTrwQz", "```\npassword=Kx9-\(below(9000))!hTrwQz\nuser=tom\n```", "| Host | Password |\n| --- | --- |\n| router | Kx9-\(below(9000))!hTrwQz |"])]
            default: [pick(["Yes", "Offen.", "- [ ] ask Tom", "---"])]
            }
        }

        mutating func note() -> String {
            var lines = below(3) == 0 ? ["---", "client: Larkspur", "odd: [ kept,  as is ]", "---"] : [], isPlain = below(5) == 0
            if below(4) > 0 { lines += ["# Halden \(words(2))", ""] } else if below(2) == 0 { isPlain = true }
            if below(3) == 0 { lines += block() + [""] }
            for _ in 0..<(1 + below(5)) {
                if !isPlain { lines.append(String(repeating: "#", count: 2 + below(3)) + " " + pick(["Notes", "Next steps", words(2), words(3)])) }
                for _ in 0...below(2) { lines += block() + [""] }
            }
            return lines.joined(separator: "\n").components(separatedBy: "\n").joined(separator: "\n")
        }

        /// The front matter and the title, and the parts below them.
        private func parts(_ note: String) -> (head: [String], parts: [[String]]) {
            var lines = note.components(separatedBy: "\n")[...], head: [String] = [], out: [[String]] = [], isIn = false
            if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { head = Array(lines[...end]); lines = lines[(end + 1)...] }
            if lines.first?.hasPrefix("# ") == true { head.append(lines.removeFirst()) }
            let isHeaded = lines.contains { $0.hasPrefix("##") && $0 != "## not a heading" }
            for line in lines {
                let starts = !isIn && (isHeaded ? line.hasPrefix("##") : !line.isEmpty && out.last?.last == "")
                if out.isEmpty || starts { out.append([]) }
                out[out.count - 1].append(line)
                if line.hasPrefix("```") { isIn.toggle() }
            }
            return (head, out)
        }

        mutating func other(_ line: String) -> String {
            guard !line.isEmpty, !line.hasPrefix("```"), !line.hasPrefix("|"), line != "---" else { return line }
            count += 1
            return line.split(separator: " ").map { $0.allSatisfy(\.isLetter) && below(3) == 0 ? words(1) : String($0) }.joined(separator: " ") + " new\(count)"
        }

        mutating func reply(to note: String) -> String {
            var out: [[String]] = []
            let all = parts(BlackOut.cover(note).text).parts, isKept = below(6) == 0
            for var part in all {
                let isHeaded = part[0].hasPrefix("##")
                switch isKept ? 0 : below(9) {
                case 1, 2: part = part.map { below(2) == 0 ? other($0) : $0 }
                case 3: part = part.prefix(isHeaded ? 1 : 0) + [other(words(4)), ""]
                case 4: if isHeaded { part[0] = pick(["## ", "### "]) + pick(["Notes", words(2)]) }
                case 5: if let last = out.last, last[0].hasPrefix("##") == isHeaded { out[out.count - 1] += part.dropFirst(isHeaded ? 1 : 0); continue }
                case 6: if below(2) == 0 { continue }
                default: break
                }
                out.append(part + (part.last == "" ? [] : [""]))
            }
            if below(4) == 0 { out.insert((all.contains { $0[0].hasPrefix("##") } ? ["## " + pick(["Notes", words(3)])] : []) + [other(words(6)), ""], at: below(out.count + 1)) }
            if below(3) == 0, out.count > 1 { out.swapAt(below(out.count), below(out.count)) }
            // An answer with the mark in it is refused.
            return out.joined().filter { !$0.contains(BlackOut.mark) }.joined(separator: "\n")
        }

        mutating func typed(in note: String) -> String {
            var (head, all) = parts(note)
            guard !all.isEmpty else { return note }
            count += 1
            let part = below(all.count), line = below(all[part].count), word = "typed\(count)x", old = all[part][line]
            let isOpen = !old.isEmpty && !old.hasPrefix("```") && !old.hasPrefix("| -") && old != "---"
            switch below(11) {
            case 0, 1: all[part].insert(words(3) + " " + word, at: line)
            case 2, 3: if isOpen { all[part][line] = old + " " + word }
            case 4: all[part].insert(word, at: all[part].count)
            case 5: if isOpen, !old.contains("Kx9-") { all[part].remove(at: line) }
            case 6: all.insert((all[part][0].hasPrefix("##") ? ["## " + pick(["Notes", words(2)])] : []) + [words(4) + " " + word, ""], at: part)
            case 7: if all.count > 1 { all.swapAt(part, below(all.count)) }
            case 8: if all.count > 1, !all[part].joined().contains("Kx9-") { all.remove(at: part) }
            case 9: all[part].insert(pick(["Yes", "- [ ] ask Tom", ""]), at: line)
            default: all[part] += ["", words(5) + " " + word]
            }
            all.removeAll(where: \.isEmpty)
            return (head + all.joined()).joined(separator: "\n")
        }
    }
}
