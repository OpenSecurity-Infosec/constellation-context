import ContextAI
import ContextVault
import Darwin
import Foundation

/// One paragraph that was made shorter: what the note says now, and every word
/// it had.
struct StretchRecord: Codable, Equatable, Sendable {
    var at: Date
    /// The note's place in the base vault, or its vault and id in another one.
    var path: String?
    /// What stands in the note.
    var text: String
    var original: String
    var stop: StretchStop
    var level: Int
}

/// The full text of every paragraph that was pulled shorter, so that it comes
/// back after ⌘Z has forgotten it: `.context/stretched/originals.jsonl`, one
/// JSON line each, only ever added to. Like the turn records beside it, and
/// unlike the rest of `.context/`, it can't be made again from the notes. It
/// holds note text, so never log one.
@MainActor
final class StretchLedger {
    private static var all: [String: StretchLedger] = [:]

    /// One for each vault, however many pages show its notes.
    static func shared(for vault: BaseVault) -> StretchLedger {
        let key = vault.state.path
        if let ledger = all[key] { return ledger }
        let ledger = StretchLedger(vault: vault)
        all[key] = ledger
        return ledger
    }

    let file: URL
    private var records: [StretchRecord] = []
    private var byText: [String: [Int]] = [:]
    private var byPath: [String: [Int]] = [:]
    /// Lengths of the short texts, to rule out most lines without reading them.
    private var lengths: Set<Int> = []
    /// Words of the records, counted once and only when they are asked for.
    private var bags: [Int: (text: Bag, original: Bag)] = [:]
    /// Goes up whenever there is more to know.
    private(set) var revision = 0
    /// How many texts were compared word by word, for the tests.
    private(set) var compared = 0
    private(set) var isLoaded = false
    private var waiting: [@MainActor () -> Void] = []

    init(vault: BaseVault) {
        file = vault.state.appendingPathComponent("stretched", isDirectory: true).appendingPathComponent("originals.jsonl")
    }

    /// Reads the file once, off the main thread. `done` runs after it, or at
    /// once when it was read before.
    func load(_ done: @escaping @MainActor () -> Void = {}) {
        guard !isLoaded else { return done() }
        waiting.append(done)
        guard waiting.count == 1 else { return }
        let file = file
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { Self.read(file) }.value
            self?.take(read)
        }
    }

    /// The same, before it returns: a paragraph is being opened, and what it
    /// said before must be known now.
    func loadNow() {
        if !isLoaded { take(Self.read(file)) }
    }

    private func take(_ read: [StretchRecord]) {
        guard !isLoaded else { return }
        let early = records.filter { !read.contains($0) }
        (records, byText, byPath, lengths, bags) = ([], [:], [:], [], [:])
        for record in read + early { remember(record) }
        isLoaded = true
        revision += 1
        let waiting = waiting
        self.waiting = []
        for done in waiting { done() }
    }

    nonisolated static func read(_ file: URL) -> [StretchRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        // A line that was cut off by a crash is left out; the others count.
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(StretchRecord.self, from: Data($0)) }
    }

    private func remember(_ record: StretchRecord) {
        byText[record.text, default: []].append(records.count)
        if let path = record.path { byPath[path, default: []].append(records.count) }
        lengths.insert(record.text.utf16.count)
        records.append(record)
        revision += 1
    }

    /// Whether these words of `text`, just as they are, were made shorter once.
    func knows(_ range: NSRange, of text: NSString) -> Bool {
        lengths.contains(range.length) && byText[text.substring(with: range)] != nil
    }

    /// Where exactly these words came from. The newest wins, and one of this
    /// very note before any other.
    func record(of text: String, in path: String?) -> StretchRecord? {
        // Two spellings of one letter are equal strings, but not the same bytes.
        let exact = (byText[text] ?? []).map { records[$0] }.filter { $0.text.utf8.elementsEqual(text.utf8) }
        return exact.last { path != nil && $0.path == path } ?? exact.last
    }

    /// What was made shorter in this note and reads as `text` now that someone
    /// changed it: most of the words are the same. Nil when `text` is as close
    /// to a full text, which is then what was changed and has all its words.
    func edited(_ text: String, in path: String?) -> StretchRecord? {
        guard let path, let here = byPath[path] else { return nil }
        compared += 1
        let words = Bag(text)
        var best: (index: Int, likeness: Double)?, full = 0.0
        for index in here {
            let bags = bags[index] ?? (Bag(records[index].text), Bag(records[index].original))
            self.bags[index] = bags
            let likeness = words.likeness(to: bags.text)
            if likeness >= max(Self.alike, best?.likeness ?? 0) { best = (index, likeness) }
            full = max(full, words.likeness(to: bags.original))
        }
        return best.flatMap { $0.likeness > full ? records[$0.index] : nil }
    }

    /// From this on two texts are taken for the same one, changed.
    nonisolated private static let alike = 0.6

    static func isAlike(_ text: String, _ other: String) -> Bool { Bag(text).likeness(to: Bag(other)) >= alike }

    private struct Bag {
        var counts: [String: Int] = [:], count = 0

        init(_ text: String) {
            for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                counts[String(word), default: 0] += 1
                count += 1
            }
        }

        /// The part of the longer text that is in both, from 0 to 1.
        func likeness(to other: Bag) -> Double {
            let most = max(count, other.count)
            guard most > 0, Double(min(count, other.count)) >= StretchLedger.alike * Double(most) else { return 0 }
            return Double(counts.reduce(0) { $0 + min($1.value, other.counts[$1.key] ?? 0) }) / Double(most)
        }
    }

    /// On the disk before this returns true. The note is changed only then.
    func keep(_ record: StretchRecord) -> Bool {
        guard var line = try? JSONEncoder().encode(record) else { return false }
        // A line of its own even after one that was cut off.
        line.insert(0x0A, at: line.startIndex)
        line.append(0x0A)
        guard (try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil else { return false }
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard line.withUnsafeBytes({ write(descriptor, $0.baseAddress, $0.count) }) == line.count, fsync(descriptor) == 0 else { return false }
        remember(record)
        return true
    }
}
