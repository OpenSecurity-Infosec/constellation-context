import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Review probes for the two-at-once change: deletions must stay deleted when
/// the other version demonstrably saw the lines, private words never lose
/// their mark, and (behind REVIEW_RANDOM) new-vs-old join behaviour over
/// random triples.
@Suite struct ReviewDeletionTests {
    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private struct Bench {
        let vault = tempVault(), store: NoteStore, id: UUID, url: URL
        init(_ text: String) throws {
            store = NoteStore(vault: vault)
            id = store.create(text: text).id
            url = try #require(store.fileURL(id: id))
        }
        /// Runs `saves` one by one, each right before a swap.
        func justBefore(_ saves: [@Sendable (URL) throws -> Void]) {
            let left = Box(saves)
            store.swap = { draft, file in
                if !left.value.isEmpty { try? left.value.removeFirst()(file) }
                return VaultFile.swap(draft, file)
            }
        }
        func everything() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: vault.scratch.path)
                .filter { $0.hasSuffix(".md") }
                .map { try String(contentsOf: vault.scratch.appendingPathComponent($0), encoding: .utf8) }
        }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
    }

    private static func save(_ text: String) -> @Sendable (URL) throws -> Void {
        { try Data(text.utf8).write(to: $0, options: .atomic) }
    }

    private static let para = "para one\npara two\npara three\n"
    private static let base = "head\n" + para + "- [ ] task\ntail\n"

    /// The person deletes a paragraph and checks the box while an outside
    /// version (which saw every line) adds a line a moment earlier.
    @Test func deletionStaysWhenOutsideSawTheLines() throws {
        let b = try Bench(Self.base)
        defer { b.done() }
        let mine = "head\n- [x] task\ntail typed\n"
        b.store.stage(id: b.id, text: mine)
        b.justBefore([Self.save("outside top\n" + Self.base)])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        let text = try #require(read(b.url))
        #expect(!text.contains("para one"), "deleted paragraph came back:\n\(text)")
        #expect(!text.contains("para two"))
        #expect(text.contains("- [x] task"))
        #expect(text.contains("outside top"))
        #expect(text.contains("tail typed"))
        #expect(try b.everything().count == 1, "no conflict copy for a clean join")
    }

    /// Deleting one sentence in the middle, outside edited elsewhere.
    @Test func aDeletedSentenceStaysDeleted() throws {
        let b = try Bench("one\ndelete me\nthree\nfour\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one\nthree\nfour typed\n")
        b.justBefore([Self.save("zero\none\ndelete me\nthree\nfour\n")])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        let text = try #require(read(b.url))
        #expect(!text.contains("delete me"), "sentence resurrected:\n\(text)")
        #expect(text.contains("zero") && text.contains("four typed"))
    }

    /// Cut and paste of a paragraph to another place, with an outside change:
    /// the paragraph appears once, at the new place.
    @Test func cutAndPasteIsNotDoubled() throws {
        let b = try Bench(Self.base)
        defer { b.done() }
        let mine = "head\n- [ ] task\n" + Self.para + "tail\n"
        b.store.stage(id: b.id, text: mine)
        b.justBefore([Self.save(Self.base + "outside end\n")])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        let text = try #require(read(b.url))
        #expect(text.components(separatedBy: "para one").count - 1 == 1, "paragraph count wrong:\n\(text)")
        #expect(text.contains("outside end"))
        #expect(try b.everything().count == 1)
    }

    /// Undo the deletion (type the paragraph back) across another outside
    /// change: restored once, outside words kept.
    @Test func undoAcrossAJoinRestoresOnce() throws {
        let b = try Bench(Self.base)
        defer { b.done() }
        b.store.stage(id: b.id, text: "head\n- [ ] task\ntail\n")
        b.justBefore([Self.save("outside top\n" + Self.base)])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        b.store.stage(id: b.id, text: "outside top\nhead\n" + Self.para + "- [ ] task\ntail\n")
        b.justBefore([Self.save("outside top\nhead\n- [ ] task\ntail\noutside end\n")])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        let text = try #require(read(b.url))
        #expect(text.components(separatedBy: "para one").count - 1 == 1, "undo result:\n\(text)")
        #expect(text.contains("outside end"))
    }

    /// Private words: every file holding them carries the mark, in the note
    /// and in any conflict copy, whichever side held the mark.
    @Test func privateWordsKeepTheirMarkUnderCollision() throws {
        let b = try Bench("#private\none\ntwo\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "#private\none typed\ntwo\n")
        b.justBefore([Self.save("one SECRETOTHER\ntwo\n")])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        for text in try b.everything() where text.contains("SECRETOTHER") || text.contains("one typed") {
            #expect(NotePrivacy.isPrivate(text: text), "unmarked private copy:\n\(text)")
        }
        #expect(try b.everything().contains { $0.contains("SECRETOTHER") }, "outside words lost entirely")
    }

    /// The mark on the outside version only: joined text is marked, and a
    /// kept copy of the unmarked side is marked too.
    @Test func privateOutsideMarksTheJoin() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one typed\ntwo\n")
        b.justBefore([Self.save("#private\none other\ntwo\n")])
        b.store.flush()
        if b.store.isUnsaved(id: b.id) { b.store.flush(certain: true) }
        let text = try #require(read(b.url))
        #expect(NotePrivacy.isPrivate(text: text), "joined text lost the mark:\n\(text)")
        for copy in try b.everything() where copy.contains("one other") {
            #expect(NotePrivacy.isPrivate(text: copy), "unmarked copy:\n\(copy)")
        }
    }

    /// REVIEW_RANDOM=N: N random triples, old join (base as-is) vs new join
    /// (common-filtered base). Differences are classified and printed;
    /// a failure means the new join lost a line the old join kept.
    @Test func randomTriplesNewAgainstOld() {
        guard let n = ProcessInfo.processInfo.environment["REVIEW_RANDOM"].flatMap(Int.init), n > 0 else { return }
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func rnd(_ bound: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int((state >> 11) % UInt64(bound))
        }
        func mutate(_ lines: [String], tag: String, allowDelete: Bool) -> [String] {
            var out = lines
            for _ in 0..<rnd(4) {
                switch rnd(3) {
                case 0: out.insert("\(tag)add\(rnd(10000))", at: rnd(out.count + 1))
                case 1 where allowDelete && out.count > 2: out.remove(at: rnd(out.count))
                default:
                    if !out.isEmpty { out[rnd(out.count)] += " \(tag)mod\(rnd(10000))" }
                }
            }
            return out
        }
        var diffs = 0, resurrections = 0, newLosses = 0, examples: [String] = []
        for _ in 0..<n {
            let baseLines = (0..<8).map { "line\($0) common words" }
            let base = baseLines.joined(separator: "\n") + "\n"
            let mine = mutate(baseLines, tag: "m", allowDelete: true).joined(separator: "\n") + "\n"
            let theirsLines = mutate(baseLines, tag: "t", allowDelete: true)
            let theirs = theirsLines.joined(separator: "\n") + "\n"
            let old = NoteMerge.join(base: base, mine: mine, theirs: theirs, body: LineMerge.join)
            let new = NoteMerge.join(base: NoteMerge.common(base, with: theirs), mine: mine, theirs: theirs, body: LineMerge.join)
            if old.text != new.text {
                diffs += 1
                // A genuine loss is a unique added token the old join kept
                // that the new join has neither in its text nor in `lost`
                // (where Rewrite puts a conflict copy). A base line one side
                // edited is superseded, not lost.
                func tokens(_ s: String) -> Set<String> {
                    Set(s.split { $0 == "\n" || $0 == " " }.map(String.init).filter { $0.hasPrefix("madd") || $0.hasPrefix("tadd") || $0.hasPrefix("mmod") || $0.hasPrefix("tmod") })
                }
                let lostTokens = tokens(old.text).subtracting(tokens(new.text)).subtracting(tokens(new.lost.joined(separator: "\n")))
                if !lostTokens.isEmpty {
                    newLosses += 1
                    if examples.count < 3 { examples.append("NEWLOSS \(lostTokens) base:\n\(base)mine:\n\(mine)theirs:\n\(theirs)old:\n\(old.text)new:\n\(new.text)lost:\n\(new.lost.joined(separator: "\n"))") }
                }
                let oldLines = Set(NoteMerge.split(old.text)), newLines = Set(NoteMerge.split(new.text))
                if !newLines.subtracting(oldLines).isEmpty { resurrections += 1 }
            }
        }
        print("random triples: \(n), join diffs: \(diffs), resurrections: \(resurrections), new-losses vs old: \(newLosses)")
        #expect(newLosses == 0, Comment(stringLiteral: examples.joined(separator: "\n---\n")))
    }

    /// REVIEW_BIG=1: join cost on disjoint 1 MB / 5 MB texts.
    @Test func bigDisjointJoinTiming() {
        guard ProcessInfo.processInfo.environment["REVIEW_BIG"] != nil else { return }
        for mb in [1, 5] {
            let n = mb * 1024 * 1024 / 100
            let base = (0..<n).map { "b\($0) " + String(repeating: "y", count: 90) }.joined(separator: "\n") + "\n"
            let mine = (0..<n).map { "m\($0) " + String(repeating: "y", count: 90) }.joined(separator: "\n") + "\n"
            let theirs = (0..<n).map { "t\($0) " + String(repeating: "z", count: 90) }.joined(separator: "\n") + "\n"
            let t0 = Date()
            let joined = NoteMerge.join(base: NoteMerge.common(base, with: theirs), mine: mine, theirs: theirs, body: LineMerge.join)
            print("big mb=\(mb) seconds=\(Date().timeIntervalSince(t0)) joinedBytes=\(joined.text.utf8.count) lost=\(joined.lost.count)")
        }
    }
}
