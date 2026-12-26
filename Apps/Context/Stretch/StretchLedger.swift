import ContextAI
import ContextVault
import CryptoKit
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
    private(set) var isLoaded = false
    private var isLoading = false

    init(vault: BaseVault) {
        file = vault.state.appendingPathComponent("stretched", isDirectory: true).appendingPathComponent("originals.jsonl")
    }

    /// Reads the file once, off the main thread. `done` runs after it, or at
    /// once when it was read before.
    func load(_ done: @escaping @MainActor () -> Void = {}) {
        guard !isLoaded else { return done() }
        guard !isLoading else { return }
        isLoading = true
        let file = file
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { Self.read(file) }.value
            guard let self else { return }
            let added = records.filter { !read.contains($0) }
            (records, byText, byPath) = ([], [:], [:])
            for record in read + added { remember(record) }
            (isLoaded, isLoading) = (true, false)
            done()
        }
    }

    nonisolated static func read(_ file: URL) -> [StretchRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        // A line that was cut off by a crash is left out; the others count.
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(StretchRecord.self, from: Data($0)) }
    }

    private func remember(_ record: StretchRecord) {
        byText[Self.key(record.text), default: []].append(records.count)
        if let path = record.path { byPath[path, default: []].append(records.count) }
        records.append(record)
    }

    private static func key(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String($0, radix: 16) }.joined(separator: ".")
    }

    /// Where these words came from. The newest wins, and one of this very note
    /// before any other. Words that were edited since are still known in the
    /// note they were in, while most of them are the same.
    func record(of text: String, in path: String?) -> StretchRecord? {
        guard !records.isEmpty else { return nil }
        if let exact = byText[Self.key(text)]?.map({ records[$0] }), !exact.isEmpty {
            return exact.last { path != nil && $0.path == path } ?? exact.last
        }
        guard let path, let here = byPath[path] else { return nil }
        let words = Self.bag(text)
        guard words.count > 0 else { return nil }
        for index in here.reversed() where records[index].original != text {
            let other = Self.bag(records[index].text)
            let shared = words.counts.reduce(0) { $0 + min($1.value, other.counts[$1.key] ?? 0) }
            if Double(shared) >= 0.6 * Double(max(words.count, other.count)) { return records[index] }
        }
        return nil
    }

    private static func bag(_ text: String) -> (counts: [String: Int], count: Int) {
        var counts: [String: Int] = [:], count = 0
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            counts[String(word), default: 0] += 1
            count += 1
        }
        return (counts, count)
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
