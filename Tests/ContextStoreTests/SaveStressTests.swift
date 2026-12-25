import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Random typing, saves and other programs' doings on one note, against real
/// files and a record of every word.
/// Every tracked word is a fixed-width token (w00001...). A word expected
/// to survive must appear in some note text (saved or unsaved in memory)
/// or some .md file under the vault (the note or a conflict copy).
///
/// Eight seeds by default; `STRESS_SEEDS=40` runs forty, and `STRESS_SEED=5`
/// just that one.

private final class StressClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

private struct StressDice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
    mutating func int(_ bound: Int) -> Int { bound <= 0 ? 0 : Int(next() % UInt64(bound)) }
    mutating func chance(_ oneIn: Int) -> Bool { int(oneIn) == 0 }
}

/// Tokens w + exactly 5 digits, not part of a longer digit run.
private func stressWords(in text: String) -> Set<String> {
    var out = Set<String>()
    let b = Array(text.utf8)
    var i = 0
    while i + 6 <= b.count {
        if b[i] == 0x77, b[i + 1] >= 48, b[i + 1] <= 57 {
            var j = i + 1
            while j < b.count, b[j] >= 48, b[j] <= 57 { j += 1 }
            if j - (i + 1) == 5 { out.insert(String(decoding: b[i..<j], as: UTF8.self)) }
            i = j
        } else { i += 1 }
    }
    return out
}

private func allMarkdown(under root: URL) -> [URL] {
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    var out: [URL] = []
    for case let url as URL in en {
        if url.pathExtension.lowercased() == "md" { out.append(url) }
    }
    return out.sorted { $0.path < $1.path }
}

private func bodyStart(_ lines: [String]) -> Int {
    guard lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) == "---" else { return 0 }
    if let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) == "---" }) { return close + 1 }
    return 0
}

@Suite struct SaveStressTests {
    static let seedList: [UInt64] = ProcessInfo.processInfo.environment["STRESS_SEED"].flatMap(UInt64.init).map { [$0] }
        ?? Array(1...(ProcessInfo.processInfo.environment["STRESS_SEEDS"].flatMap(UInt64.init) ?? 8))

    @Test(arguments: seedList)
    func randomSteps(seed: UInt64) throws {
        try run(seed: seed)
    }

    private func run(seed: UInt64) throws {
        var dice = StressDice(state: seed &* 0x9E3779B97F4A7C15 | 1)
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let clock = StressClock()
        let store = NoteStore(vault: vault)
        store.now = { clock.now }
        let fm = FileManager.default

        var counter = 0
        func freshWord() -> String {
            counter += 1
            return String(format: "w%05d", counter)
        }
        var personWords = Set<String>()
        var outsideWords = Set<String>()
        var log: [String] = []
        var counts: [String: Int] = [:]
        var isLocked = false
        var needsSettleBeforeRename = false

        var initialWords: [String] = []
        for _ in 0..<6 { let w = freshWord(); initialWords.append(w); personWords.insert(w) }
        let initial = "---\ntags: [a, b]\nprivate: false\n---\n"
            + initialWords.map { "line \($0)" }.joined(separator: "\n") + "\n"
        var primary = store.create(text: initial).id
        func primaryURL() -> URL? { store.fileURL(id: primary) }

        func unionTexts() -> [String] {
            var texts = store.allNotes.map(\.text)
            for url in allMarkdown(under: vault.root) {
                if let data = try? Data(contentsOf: url), let t = NoteStore.decode(data) { texts.append(t) }
            }
            return texts
        }
        func checkWords(_ step: Int) -> Bool {
            let all = unionTexts()
            let joined = all.joined(separator: "\n")
            let missingP = personWords.filter { !joined.contains($0) }
            let missingO = outsideWords.filter { !joined.contains($0) }
            guard missingP.isEmpty, missingO.isEmpty else {
                let nt = store.note(id: primary)?.text ?? "<nil>"
                for u in allMarkdown(under: vault.root) {
                    let c = (try? String(contentsOf: u, encoding: .utf8)) ?? "?"
                }
                Issue.record("seed \(seed) step \(step) LOST person=\(missingP.sorted()) outside=\(missingO.sorted()) log=\(log.suffix(30))")
                return false
            }
            return true
        }
        func copiesNow() -> [URL] {
            allMarkdown(under: vault.root).filter { $0.lastPathComponent.contains("(conflict)") }
        }
        func presentWords() -> Set<String> {
            var s = Set<String>()
            for t in unionTexts() { s.formUnion(stressWords(in: t)) }
            return s
        }
        func ensurePrimary() {
            if store.note(id: primary) == nil {
                let w = freshWord(); personWords.insert(w)
                primary = store.create(text: "line \(w)\n").id
            }
        }
        func checkPrivacy(mineBefore: String?, theirsData: Data?, copiesBefore: Set<URL>, step: Int) -> Bool {
            // Mid-op states (doubt pending, still unsaved after a skipped
            // reload) are not merge results. Checkpoint checks privacy
            // after a full settle instead; this only guards copies made
            // by a flush that actually wrote.
            if store.isInDoubt || personRemovedPrivate { return true }
            guard !isLocked, let mineBefore, let theirsData, let theirs = NoteStore.decode(theirsData) else { return true }
            let priv = NotePrivacy.isPrivate(text: mineBefore) || NotePrivacy.isPrivate(text: theirs)
            guard priv, !theirs.isEmpty else { return true }
            var ok = true
            if let url = primaryURL(), let data = try? Data(contentsOf: url), let main = NoteStore.decode(data),
               !NotePrivacy.isPrivate(text: main), mineBefore != theirs {
                Issue.record("seed \(seed) step \(step) PRIVACY main lost private flag mine=\(mineBefore.debugDescription) theirs=\(theirs.debugDescription) main=\(main.debugDescription) log=\(log.suffix(20))")
                ok = false
            }
            for url in copiesNow() where !copiesBefore.contains(url) {
                if let d = try? Data(contentsOf: url), !NotePrivacy.isPrivate(data: d) {
                    Issue.record("seed \(seed) step \(step) PRIVACY new copy not private \(url.lastPathComponent) log=\(log.suffix(20))")
                    ok = false
                }
            }
            return ok
        }
        func doFlush(step: Int, certain: Bool = false) -> Bool {
            let mine = store.note(id: primary)?.text
            let theirs = primaryURL().flatMap { try? Data(contentsOf: $0) }
            let before = Set(copiesNow())
            store.flush(certain: certain)
            if certain { needsSettleBeforeRename = false }
            guard !store.isUnsaved(id: primary) else { return true }
            return checkPrivacy(mineBefore: mine, theirsData: theirs, copiesBefore: before, step: step)
        }
        func doReload(step: Int) -> Bool {
            let mine = store.note(id: primary)?.text
            let theirs = primaryURL().flatMap { try? Data(contentsOf: $0) }
            let before = Set(copiesNow())
            _ = store.reloadFromDisk()
            needsSettleBeforeRename = false
            if store.note(id: primary).map { NotePrivacy.isPrivate(text: $0.text) } == true { personRemovedPrivate = false }
            guard !store.isUnsaved(id: primary) else { return true }
            return checkPrivacy(mineBefore: mine, theirsData: theirs, copiesBefore: before, step: step)
        }
        func settle(step: Int) -> Bool {
            if isLocked, let url = primaryURL() {
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
                isLocked = false
            }
            clock.now += 2.5
            guard doFlush(step: step) else { return false }
            clock.now += 2.5
            guard doReload(step: step) else { return false }
            guard doFlush(step: step) else { return false }
            _ = doReload(step: step)
            return true
        }
        func linesOf(_ text: String) -> [String] { text.components(separatedBy: "\n") }
        func stageLines(_ lines: [String]) { store.stage(id: primary, text: lines.joined(separator: "\n")) }
        func bodyRange(_ lines: [String]) -> Range<Int> {
            let start = bodyStart(lines)
            var end = lines.count
            if end > start, lines[end - 1].isEmpty { end -= 1 }
            return start..<max(start, end)
        }
        func bump(_ url: URL) {
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(Double(dice.int(5) + 1))], ofItemAtPath: url.path)
        }
        func outsideWrite(_ text: String, atomic: Bool = false) -> Bool {
            guard let url = primaryURL() else { return false }
            let data = Data(text.utf8)
            do {
                if atomic { try data.write(to: url, options: .atomic); needsSettleBeforeRename = true }
                else { try data.write(to: url); bump(url) }
            } catch { return false }
            return true
        }
        /// Current file as (plain text without BOM, hadBOM, hadCRLF).
        func filePlain() -> (String, Bool, Bool)? {
            guard let url = primaryURL(), let data = try? Data(contentsOf: url), var t = NoteStore.decode(data) else { return nil }
            let bom = data.starts(with: NoteStore.byteOrderMark)
            if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
            let crlf = t.contains("\r\n")
            return (LineEndings.plain(t), bom, crlf)
        }
        func encodeLike(_ plain: String, bom: Bool, crlf: Bool) -> String {
            (bom ? "\u{FEFF}" : "") + (crlf ? plain.replacingOccurrences(of: "\n", with: "\r\n") : plain)
        }
        var headerKeys = Set<String>()
        var personRemovedPrivate = false
        var transformKind = 0
        func checkpoint(step: Int) -> Bool {
            let cleanBefore = !store.isUnsaved(id: primary) && !isLocked && !store.isInDoubt
            let beforeBytes = primaryURL().flatMap { try? Data(contentsOf: $0) }
            let beforeMtime = primaryURL().flatMap { (try? fm.attributesOfItem(atPath: $0.path)[.modificationDate]) as? Date }
            let privBefore = (store.note(id: primary).map { NotePrivacy.isPrivate(text: $0.text) } ?? false)
                || (primaryURL().flatMap { try? Data(contentsOf: $0) }.flatMap { NoteStore.decode($0) }.map { NotePrivacy.isPrivate(text: $0) } ?? false)
            let copiesBeforeSettle = Set(copiesNow())
            guard settle(step: step) else { return false }
            if privBefore, !personRemovedPrivate, !store.isInDoubt, !store.isUnsaved(id: primary),
               let url = primaryURL(), let data = try? Data(contentsOf: url), let mainText = NoteStore.decode(data),
               !NotePrivacy.isPrivate(text: mainText) {
                Issue.record("seed \(seed) step \(step) PRIVACY-AT-SETTLE main not private log=\(log.suffix(20))")
                return false
            }
            if privBefore, !personRemovedPrivate {
                for url in copiesNow() where !copiesBeforeSettle.contains(url) {
                    if let d = try? Data(contentsOf: url), !NotePrivacy.isPrivate(data: d) {
                        Issue.record("seed \(seed) step \(step) PRIVACY-AT-SETTLE new copy not private \(url.lastPathComponent) log=\(log.suffix(20))")
                        return false
                    }
                }
            }
            if cleanBefore, let beforeBytes, let url = primaryURL() {
                let after = try? Data(contentsOf: url)
                let afterMtime = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
                if after != beforeBytes || afterMtime != beforeMtime {
                    Issue.record("seed \(seed) step \(step) WROTE-WHEN-CLEAN bytesSame=\(after == beforeBytes) mtimeSame=\(afterMtime == beforeMtime) log=\(log.suffix(20))")
                    return false
                }
            }
            // A second settle must not mint more copies.
            let countBefore = copiesNow().count
            let wasInDoubt = store.isInDoubt
            guard settle(step: step) else { return false }
            if !wasInDoubt && copiesNow().count != countBefore {
                Issue.record("seed \(seed) step \(step) COPIES-GREW-ON-RESETTLE \(countBefore)->\(copiesNow().count) log=\(log.suffix(20))")
                return false
            }
            // Never the same twice for one note. A note made anew after its
            // file was deleted is another one.
            let copies = copiesNow().map { ($0.lastPathComponent.components(separatedBy: " (conflict)")[0], try? Data(contentsOf: $0)) }
            for (n, copy) in copies.enumerated() where copies[..<n].contains(where: { $0 == copy }) {
                Issue.record("seed \(seed) step \(step) SAME-COPY-TWICE \(copy.0) log=\(log.suffix(20))")
                return false
            }
            if let mainText = store.note(id: primary)?.text {
                let plainMain = LineEndings.plain(mainText)
                let everywhere = plainMain + "\n" + unionTexts().joined(separator: "\n")
                let missingKeys = headerKeys.filter { !everywhere.contains($0) }
                if !missingKeys.isEmpty {
                    Issue.record("seed \(seed) step \(step) HEADER-KEYS-LOST \(missingKeys.sorted()) log=\(log.suffix(20))")
                    return false
                }
            }
            return checkWords(step)
        }

        for step in 0..<250 {
            ensurePrimary()
            let roll = dice.int(100)
            var name = "?"
            switch roll {
            case 0..<25:
                name = "type-append"
                guard let text = store.note(id: primary)?.text else { break }
                var lines = linesOf(text)
                let w = freshWord(); personWords.insert(w)
                let range = bodyRange(lines)
                let at = range.isEmpty ? range.lowerBound : range.lowerBound + dice.int(range.count + 1)
                lines.insert("para \(w)", at: min(at, lines.count))
                stageLines(lines)
            case 25..<35:
                name = "type-edit-line"
                guard let text = store.note(id: primary)?.text else { break }
                var lines = linesOf(text)
                let range = bodyRange(lines)
                if !range.isEmpty {
                    let i = range.lowerBound + dice.int(range.count)
                    let w = freshWord(); personWords.insert(w)
                    lines[i] += " \(w)"
                    stageLines(lines)
                }
            case 35..<40:
                name = "type-delete-line"
                guard let text = store.note(id: primary)?.text else { break }
                var lines = linesOf(text)
                let range = bodyRange(lines)
                if range.count > 2 {
                    let i = range.lowerBound + dice.int(range.count)
                    let gone = stressWords(in: lines[i])
                    personWords.subtract(gone); outsideWords.subtract(gone)
                    lines.remove(at: i)
                    stageLines(lines)
                }
            case 40..<44:
                name = "type-delete-word"
                guard let text = store.note(id: primary)?.text else { break }
                var lines = linesOf(text)
                let range = bodyRange(lines)
                let candidates = range.filter { !stressWords(in: lines[$0]).isEmpty }
                if let i = candidates.randomElement(using: &dice), let w = stressWords(in: lines[i]).randomElement(using: &dice) {
                    lines[i] = lines[i].replacingOccurrences(of: w, with: "gone")
                    personWords.remove(w); outsideWords.remove(w)
                    stageLines(lines)
                }
            case 44..<47:
                name = dice.chance(2) ? "type-private-on" : "type-private-off"
                guard let text = store.note(id: primary)?.text else { break }
                var lines = linesOf(text)
                let range = bodyRange(lines)
                if !range.isEmpty {
                    let i = range.lowerBound
                    if lines[i].contains("#private") { lines[i] = lines[i].replacingOccurrences(of: " #private", with: "") }
                    else { lines[i] += " #private" }
                    let newText = lines.joined(separator: "\n")
                    if NotePrivacy.isPrivate(text: text) && !NotePrivacy.isPrivate(text: newText) { personRemovedPrivate = true }
                    if NotePrivacy.isPrivate(text: newText) { personRemovedPrivate = false }
                    stageLines(lines)
                }
            case 47..<52:
                name = "flush"
                if !doFlush(step: step) { return }
            case 52..<55:
                name = "update"
                guard let text = store.note(id: primary)?.text else { break }
                var lines = linesOf(text)
                let w = freshWord(); personWords.insert(w)
                lines.insert("para \(w)", at: max(bodyStart(lines), lines.count - 1))
                try! store.update(id: primary, text: lines.joined(separator: "\n"), from: text)
            case 55..<65:
                name = "reload"
                if !doReload(step: step) { return }
            default:
                name = "?"
            }
            if name != "?" {
                counts[name, default: 0] += 1; log.append("\(step):\(name)")
                if !checkWords(step) { return }
                if step % 25 == 24 && !checkpoint(step: step) { return }
                continue
            }
            // Outside program (roll >= 65 above).
            let sub = dice.int(100)
            switch sub {
            case 0..<30:
                name = "outside-append"
                guard !isLocked, let (plain, bom, crlf) = filePlain() else { break }
                let w = freshWord(); outsideWords.insert(w)
                var lines = linesOf(plain)
                let range = bodyRange(lines)
                let at = range.lowerBound + dice.int(range.count + 1)
                lines.insert("para \(w)", at: min(at, lines.count))
                _ = outsideWrite(encodeLike(lines.joined(separator: "\n"), bom: bom, crlf: crlf))
            case 30..<40:
                name = "outside-edit-line"
                guard !isLocked, let (plain, bom, crlf) = filePlain() else { break }
                var lines = linesOf(plain)
                let range = bodyRange(lines)
                if !range.isEmpty {
                    let i = range.lowerBound + dice.int(range.count)
                    let w = freshWord(); outsideWords.insert(w)
                    lines[i] += " \(w)"
                    _ = outsideWrite(encodeLike(lines.joined(separator: "\n"), bom: bom, crlf: crlf))
                }
            case 40..<50:
                name = "outside-atomic"
                guard !isLocked, let (plain, bom, crlf) = filePlain() else { break }
                let w = freshWord(); outsideWords.insert(w)
                _ = outsideWrite(encodeLike(plain + "para \(w)\n", bom: bom, crlf: crlf), atomic: true)
            case 50..<55:
                name = "outside-truncate-write"
                guard !isLocked, let url = primaryURL(), let (plain, bom, crlf) = filePlain() else { break }
                let w = freshWord(); outsideWords.insert(w)
                let full = encodeLike(plain + "para \(w)\n", bom: bom, crlf: crlf)
                try? Data().write(to: url)
                clock.now += 0.2
                try? Data(full.utf8).write(to: url); bump(url)
            case 55..<60:
                name = "outside-empty"
                guard !isLocked, let url = primaryURL() else { break }
                let dirtyBefore = store.isUnsaved(id: primary)
                let mineWords = store.note(id: primary).map { stressWords(in: $0.text) } ?? []
                outsideWords.formIntersection(mineWords)
                try? Data().write(to: url); bump(url)
                clock.now += 2.5
                if !doReload(step: step) { return }
                clock.now += 2.5
                if !doReload(step: step) { return }
                if !dirtyBefore {
                    let present = presentWords()
                    personWords.formIntersection(present); outsideWords.formIntersection(present)
                }
            case 60..<68:
                name = "outside-nonutf8"
                guard !isLocked, let url = primaryURL() else { break }
                let mineWords = store.note(id: primary).map { stressWords(in: $0.text) } ?? []
                outsideWords.formIntersection(mineWords)
                let bytes = Data([0xFF, 0xFE, 0x1F, 0x8B, 0x00, 0x41, UInt8(dice.int(200) + 30)])
                try? bytes.write(to: url); bump(url)
            case 68..<75:
                name = "outside-delete"
                guard !isLocked, let url = primaryURL() else { break }
                let dirtyBefore = store.isUnsaved(id: primary)
                if dirtyBefore {
                    let mineWords = store.note(id: primary).map { stressWords(in: $0.text) } ?? []
                    outsideWords.formIntersection(mineWords)
                    try? fm.removeItem(at: url)
                    if !doFlush(step: step) { return }
                } else {
                    try? fm.removeItem(at: url)
                    if !doReload(step: step) { return }
                    let present = presentWords()
                    personWords.formIntersection(present); outsideWords.formIntersection(present)
                }
            case 75..<80:
                name = "outside-recreate"
                guard !isLocked else { break }
                let url = primaryURL() ?? vault.scratch.appendingPathComponent("Recreated-\(seed).md")
                if !fm.fileExists(atPath: url.path) {
                    let w = freshWord(); outsideWords.insert(w)
                    try? Data("line \(w)\n".utf8).write(to: url); bump(url)
                    needsSettleBeforeRename = true
                    if !doReload(step: step) { return }
                }
            case 80..<84:
                name = "outside-rename"
                guard !needsSettleBeforeRename, let url = primaryURL(), fm.fileExists(atPath: url.path) else { break }
                let dest = vault.scratch.appendingPathComponent("Renamed-\(seed)-\(step).md")
                try? fm.moveItem(at: url, to: dest)
                if !doReload(step: step) { return }
            case 84..<86:
                name = "outside-case-rename"
                guard !needsSettleBeforeRename, let url = primaryURL(), fm.fileExists(atPath: url.path) else { break }
                let fname = url.lastPathComponent
                let flipped = fname == fname.lowercased() ? fname.uppercased() : fname.lowercased()
                let dest = url.deletingLastPathComponent().appendingPathComponent(flipped)
                do { try fm.moveItem(at: url, to: dest) }
                catch {
                    let tmp = url.deletingLastPathComponent().appendingPathComponent("CaseTmp-\(seed)-\(step).md")
                    try? fm.moveItem(at: url, to: tmp)
                    try? fm.moveItem(at: tmp, to: dest)
                }
                if !doReload(step: step) { return }
            case 86..<90:
                name = "outside-trash-back"
                guard let url = primaryURL(), fm.fileExists(atPath: url.path) else { break }
                let trashDest = store.trashFolder.appendingPathComponent("TrashBack-\(seed)-\(step).md")
                let backDest = vault.scratch.appendingPathComponent("Back-\(seed)-\(step).md")
                try? fm.moveItem(at: url, to: trashDest)
                if !doReload(step: step) { return }
                try? fm.moveItem(at: trashDest, to: backDest)
                if !doReload(step: step) { return }
            case 90..<92:
                name = "outside-move-out"
                guard let url = primaryURL(), fm.fileExists(atPath: url.path) else { break }
                let dirtyBefore = store.isUnsaved(id: primary)
                let dest = vault.root.appendingPathComponent("Away-\(seed)-\(step).md")
                try? fm.moveItem(at: url, to: dest)
                if !doReload(step: step) { return }
                if store.note(id: primary) == nil || !dirtyBefore {
                    let present = presentWords()
                    if !dirtyBefore { personWords.formIntersection(present) }
                    outsideWords.formIntersection(present)
                }
            case 92..<95:
                name = "outside-transform"
                guard !isLocked, let (plain, bom, crlf) = filePlain() else { break }
                let kind = transformKind; transformKind = (transformKind + 1) % 5
                var text = ""
                switch kind {
                case 0: text = encodeLike(plain, bom: bom, crlf: true)
                case 1:
                    text = linesOf(plain).enumerated().map { $0.offset % 2 == 0 ? $0.element + "\r\n" : $0.element + "\n" }.joined()
                    if plain.hasSuffix("\n") == false { text = String(text.dropLast(text.hasSuffix("\r\n") ? 2 : 1)) }
                case 2: text = encodeLike(plain.hasSuffix("\n") ? String(plain.dropLast()) : plain, bom: bom, crlf: crlf)
                case 3: text = encodeLike(plain, bom: true, crlf: crlf)
                default:
                    let w = freshWord(); outsideWords.insert(w)
                    text = encodeLike(plain + "emoji 👩‍👧‍👦 café \(w)\n", bom: bom, crlf: crlf)
                }
                _ = outsideWrite(text)
                if kind == 1, plain.hasSuffix("\n") { /* trailing handled above */ }
            case 95..<97:
                name = "outside-header"
                guard !isLocked, let (plain, bom, crlf) = filePlain() else { break }
                var lines = linesOf(plain)
                let keyLine = dice.chance(3) ? "private: true" : "hdr\(counter): x"
                if keyLine == "private: true" { personRemovedPrivate = false }
                if keyLine != "private: true" { headerKeys.insert(keyLine) }
                if lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) == "---", let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) == "---" }) {
                    lines.insert(keyLine, at: close)
                } else {
                    lines.insert(contentsOf: ["---", keyLine, "---"], at: 0)
                }
                _ = outsideWrite(encodeLike(lines.joined(separator: "\n"), bom: bom, crlf: crlf))
            default:
                name = "outside-readonly-toggle"
                guard let url = primaryURL(), fm.fileExists(atPath: url.path) else { break }
                isLocked.toggle()
                try? fm.setAttributes([.posixPermissions: isLocked ? 0o444 : 0o644], ofItemAtPath: url.path)
            }
            if ["outside-empty", "outside-nonutf8", "outside-delete", "outside-move-out"].contains(name) {
                let everywhere = unionTexts().joined(separator: "\n")
                headerKeys = headerKeys.filter { everywhere.contains($0) }
            }
            counts[name, default: 0] += 1; log.append("\(step):\(name)")
            if !checkWords(step) { return }
            if step % 25 == 24 && !checkpoint(step: step) { return }
        }
        clock.now += 3
        if !doFlush(step: 999, certain: true) { return }
        if !doReload(step: 999) { return }
        if !checkpoint(step: 999) { return }
    }


    // MARK: - One thing at a time

    @Test func preservedMtimeReloadIsSeen() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let store = NoteStore(vault: vault)
        let id = store.create(text: "one\n").id
        let url = try #require(store.fileURL(id: id))
        func mtime(_ u: URL) -> Date? { try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        var date = try #require(mtime(url))
        try Data("one outsideword\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        _ = store.reloadFromDisk()
        #expect(store.note(id: id)?.text == "one outsideword\n", "reload missed an edit that preserved the mtime exactly")
    }

    @Test func caseOnlyRenameProbe() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let store = NoteStore(vault: vault)
        let id = store.create(text: "one\n").id
        let url = try #require(store.fileURL(id: id))
        let dest = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent.uppercased())
        var directOK = true
        do { try FileManager.default.moveItem(at: url, to: dest) } catch { directOK = false }
        if !directOK {
            let tmp = url.deletingLastPathComponent().appendingPathComponent("CaseProbeTmp.md")
            try FileManager.default.moveItem(at: url, to: tmp)
            try FileManager.default.moveItem(at: tmp, to: dest)
        }
        _ = store.reloadFromDisk()
        store.flush()
        #expect(store.allNotes.map(\.id) == [id])
        #expect(store.note(id: id)?.text == "one\n")
    }

    @Test func folderDisappearsAndReturns() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let store = NoteStore(vault: vault)
        let id = store.create(text: "one\n").id
        store.stage(id: id, text: "one typed\n")
        try FileManager.default.removeItem(at: vault.scratch)
        store.flush(certain: true)
        _ = store.reloadFromDisk()
        try FileManager.default.createDirectory(at: vault.scratch, withIntermediateDirectories: true)
        _ = store.reloadFromDisk()
        store.flush(certain: true)
        _ = store.reloadFromDisk()
        #expect(store.note(id: id)?.text == "one typed\n")
        let url = try #require(store.fileURL(id: id))
        #expect((try? String(contentsOf: url, encoding: .utf8)) == "one typed\n")
    }

    @Test func symlinkedVaultRoot() throws {
        let real = tempVault(); defer { try? FileManager.default.removeItem(at: real.root) }
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: real.root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real.root)
        defer { try? FileManager.default.removeItem(at: link) }
        let vault = BaseVault(root: link)
        let store = NoteStore(vault: vault)
        let id = store.create(text: "one\n").id
        let url = try #require(store.fileURL(id: id))
        store.stage(id: id, text: "one typed\n")
        let renamed = url.deletingLastPathComponent().appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: url, to: renamed)
        _ = store.reloadFromDisk()
        store.flush()
        _ = store.reloadFromDisk()
        #expect(store.allNotes.map(\.id) == [id], "notes=\(store.allNotes.map(\.id))")
        #expect(store.note(id: id)?.text == "one typed\n")
        #expect(NoteStore(vault: vault).note(id: id)?.text == "one typed\n")
        #expect(NoteStore(vault: real).note(id: id)?.text == "one typed\n")
    }

    @Test func privateVarRoot() throws {
        let root = URL(fileURLWithPath: "/private/tmp/pv-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = BaseVault(root: root)
        let store = NoteStore(vault: vault)
        let id = store.create(text: "one\n").id
        let url = try #require(store.fileURL(id: id))
        let renamed = url.deletingLastPathComponent().appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: url, to: renamed)
        store.stage(id: id, text: "one typed\n")
        _ = store.reloadFromDisk()
        store.flush()
        #expect(store.allNotes.map(\.id) == [id])
        #expect(store.note(id: id)?.text == "one typed\n")
        let fresh2 = NoteStore(vault: vault)
        #expect(fresh2.note(id: id)?.text == "one typed\n")
    }

    @Test func noTempFilesAfterManySaves() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let store = NoteStore(vault: vault)
        let id = store.create(text: "one\n").id
        for i in 0..<50 { store.stage(id: id, text: "v\(i)\n"); store.flush() }
        var leftovers: [String] = []
        for dir in [vault.scratch, vault.state, vault.trash] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                if name.hasPrefix(".") || name.contains(".tmp") { leftovers.append("\(dir.lastPathComponent)/\(name)") }
            }
        }
        #expect(leftovers.isEmpty)
    }

    @Test func twoStoresStaleIndexWordsSurvive() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let a = NoteStore(vault: vault)
        let b = NoteStore(vault: vault) // opened before A writes anything
        let na = a.create(text: "alpha\n")
        let nb = b.create(text: "bravo\n")
        _ = a.reloadFromDisk(); _ = b.reloadFromDisk()
        a.stage(id: na.id, text: "alpha typed\n"); a.flush()
        b.stage(id: nb.id, text: "bravo typed\n"); b.flush()
        _ = a.reloadFromDisk(); _ = b.reloadFromDisk()
        let fresh = NoteStore(vault: vault)
        let texts = Set(fresh.allNotes.map(\.text))
        #expect(texts == ["alpha typed\n", "bravo typed\n"])
    }
    @Test func dirtyNoteEmptiedFileSettlesByReload() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let clock = StressClock()
        let store = NoteStore(vault: vault); store.now = { clock.now }
        let id = store.create(text: "one\ntwo\n").id
        let url = try #require(store.fileURL(id: id))
        store.stage(id: id, text: "one typed\ntwo\n")
        try Data().write(to: url)
        clock.now += 2.5
        _ = store.reloadFromDisk()
        clock.now += 2.5
        _ = store.reloadFromDisk()
        #expect(store.note(id: id)?.text == "one typed\ntwo\n")
        #expect((try? String(contentsOf: url, encoding: .utf8)) == "one typed\ntwo\n")
    }

    @Test func dirtyNoteEmptiedFileSettlesByFlush() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let clock = StressClock()
        let store = NoteStore(vault: vault); store.now = { clock.now }
        let id = store.create(text: "one\ntwo\n").id
        let url = try #require(store.fileURL(id: id))
        store.stage(id: id, text: "one typed\ntwo\n")
        try Data().write(to: url)
        clock.now += 2.5
        store.flush()
        clock.now += 2.5
        store.flush()
        #expect(store.note(id: id)?.text == "one typed\ntwo\n")
        #expect((try? String(contentsOf: url, encoding: .utf8)) == "one typed\ntwo\n")
    }
    @Test func behindThenEmptyProbe() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let clock = StressClock()
        let fm = FileManager.default
        let store = NoteStore(vault: vault); store.now = { clock.now }
        let id = store.create(text: "l1 w00001\nl2 w00002\n").id
        let url = try #require(store.fileURL(id: id))
        func bump() { try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(3)], ofItemAtPath: url.path) }
        // Outside adds a header and a word; person flushes stale typing -> merged put, entry behind.
        try Data("---\nhdr: x\n---\nl1 w00001\nl2 w00002 w00003\n".utf8).write(to: url); bump()
        store.stage(id: id, text: "l1 w00001\nl2 w00002\npara w00004\n")
        store.flush()
        // Person keeps typing from the stale (headerless) note.
        store.stage(id: id, text: "l1 w00001\nl2 w00002\npara w00004\npara w00005\n")
        // Outside empties the file.
        try Data().write(to: url); bump()
        clock.now += 2.5
        _ = store.reloadFromDisk()
        clock.now += 2.5
        _ = store.reloadFromDisk()
        #expect(store.note(id: id)?.text.contains("w00001") == true)
        #expect(store.note(id: id)?.text.contains("w00004") == true)
        #expect(store.note(id: id)?.text.contains("w00005") == true)
    }
    @Test func simpleEofAppendThenEmptyProbe() throws {
        let vault = tempVault(); defer { try? FileManager.default.removeItem(at: vault.root) }
        let clock = StressClock()
        let store = NoteStore(vault: vault); store.now = { clock.now }
        let id = store.create(text: "one\ntwo\n").id
        let url = try #require(store.fileURL(id: id))
        // Only unsaved edit: an append at EOF.
        store.stage(id: id, text: "one\ntwo\nthree\n")
        try Data().write(to: url)
        clock.now += 2.5
        _ = store.reloadFromDisk()
        clock.now += 2.5
        _ = store.reloadFromDisk()
        #expect(store.note(id: id)?.text == "one\ntwo\nthree\n")
        // Contrast: unsaved edit in the middle survives the same emptying.
        let id2 = store.create(text: "one\ntwo\n").id
        let url2 = try #require(store.fileURL(id: id2))
        store.stage(id: id2, text: "one typed\ntwo\n")
        try Data().write(to: url2)
        clock.now += 2.5
        _ = store.reloadFromDisk()
        clock.now += 2.5
        _ = store.reloadFromDisk()
        #expect(store.note(id: id2)?.text == "one typed\ntwo\n")
    }

    /// Two stores on one folder, as two programs have, typing into one note
    /// and their own at the same time. No limit on how long it takes.
    @Test func twoAtOnceLoseNothing() async throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let shared = NoteStore(vault: vault).create(text: "shared\nA\nB\n").id
        let rounds = 120
        await withTaskGroup(of: Void.self) { group in
            for label in ["a", "b"] {
                group.addTask {
                    let store = NoteStore(vault: vault)
                    var own = store.create(text: "own \(label)\n").id
                    for i in 0..<rounds {
                        store.reloadFromDisk()
                        for (id, word) in [(shared, "\(label)s\(i)."), (own, "\(label)o\(i).")] {
                            guard let text = store.note(id: id)?.text else { Issue.record("a note is gone"); return }
                            // At the end, where they always meet, or each its own line.
                            store.stage(id: id, text: i % 2 == 0 ? text + word + "\n" : text.replacingOccurrences(of: "\n\(label.uppercased())", with: "\n\(label.uppercased()) \(word)") + (id == own ? word + "\n" : ""))
                            store.flush()
                            if store.isUnsaved(id: id) { store.flush(certain: true) }
                        }
                        if i % 20 == 19 {
                            store.trash(id: own)
                            if i % 40 == 39 { store.restore(id: own) } else { own = store.create(text: "own \(label) \(i)\n").id }
                        }
                    }
                    store.reloadFromDisk()
                    store.flush(certain: true)
                }
            }
        }
        let all = allMarkdown(under: vault.root).compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        for label in ["a", "b"] {
            #expect((0..<rounds).filter { !all.contains("\(label)s\($0).") } == [])
            #expect((0..<rounds).filter { !all.contains("\(label)o\($0).") } == [])
        }
        let hidden = try FileManager.default.contentsOfDirectory(atPath: vault.scratch.path).filter { $0.hasPrefix(".") }
        #expect(hidden == [])
    }
}
