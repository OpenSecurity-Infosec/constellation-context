import ContextAI
import ContextStore
import ContextVault
import Foundation
import Synchronization

/// Remembers which words an AI wrote, so that they are never taken for the
/// person's own voice: the suggestions that were taken, and the answers and
/// proposals that were put into a note. It keeps marks of them (`AIWords`) and
/// never the words. What other AIs changed and what was pulled shorter is on
/// record in the vault already, and is added from there.
final class WriterLedger: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var at: Date
        /// The note, relative to the vault.
        var note: String?
        /// Marks as bytes, eight for each.
        var marks: Data
        /// A suggestion of the writer's own that was taken.
        var isSuggestion: Bool
    }

    /// The app's own. A test runs in another bundle and gets one that keeps
    /// nothing on the disk.
    static let shared = WriterLedger(file: supportFolder?.appendingPathComponent("writer-ai.jsonl"))

    static var supportFolder: URL? {
        guard Bundle.main.bundleIdentifier == "app.constellation.Context" else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ConstellationContext", isDirectory: true)
    }

    private struct State {
        var entries: [Entry] = []
        var isLoaded = false
        /// The file is there and can't be read.
        var isDamaged = false
        /// The marks of a vault's own records, until one of them changes.
        var vaults: [String: (signature: String, marks: Set<UInt64>)] = [:]
    }

    private let file: URL?
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "context.writer.ledger", qos: .utility)

    init(file: URL?) { self.file = file }

    // MARK: - Writing

    /// An AI's words went into a note. `before` is what stood there, so that
    /// the person's own words in it stay theirs.
    func wrote(_ text: String, replacing before: String = "", in note: String?, isSuggestion: Bool = false, at: Date = Date()) {
        let marks = AIWords.marks(of: text).subtracting(AIWords.marks(of: before))
        guard !marks.isEmpty else { return }
        let entry = Entry(at: at, note: note, marks: Self.data(marks), isSuggestion: isSuggestion)
        load()
        state.withLock { $0.entries.append(entry) }
        guard let file else { return }
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard var line = try? encoder.encode(entry) else { return }
            line.append(0x0A)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                // A line that a crash cut off must not swallow this one.
                if let end = try? handle.seekToEnd(), end > 0 { line.insert(0x0A, at: 0) }
                try? handle.write(contentsOf: line)
            } else if !FileManager.default.fileExists(atPath: file.path) {
                try? line.write(to: file, options: .atomic)
            }
        }
    }

    /// For the end of a test, and before the app ends.
    func finishWriting() { queue.sync {} }

    // MARK: - Reading

    private func load() {
        state.withLock { state in
            guard !state.isLoaded else { return }
            state.isLoaded = true
            guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
            guard let data = try? Data(contentsOf: file) else { state.isDamaged = true; return }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            state.entries = data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
            if state.entries.isEmpty, !data.isEmpty { state.isDamaged = true }
        }
    }

    /// Every mark that is known for this vault. Nil when it can't be known:
    /// then no page may pass for the person's own.
    func marks(_ vault: BaseVault) async -> Set<UInt64>? {
        load()
        let (own, isDamaged) = state.withLock { state in
            (state.entries.reduce(into: Set<UInt64>()) { $0.formUnion(Self.marks($1.marks)) }, state.isDamaged)
        }
        guard !isDamaged, let recorded = records(of: vault) else { return nil }
        return own.union(recorded)
    }

    /// What the vault's own records say an AI wrote.
    private func records(of vault: BaseVault) -> Set<UInt64>? {
        let turns = vault.state.appendingPathComponent("turns", isDirectory: true)
        let stretched = vault.state.appendingPathComponent("stretched/originals.jsonl")
        let signature = Self.signature(turns) + Self.signature(stretched)
        let key = vault.root.path
        if let known = state.withLock({ $0.vaults[key] }), known.signature == signature { return known.marks }
        let list = Workspace(vault: vault).agentTurns()
        // A record that can't be read may hold half of a note.
        guard list.damaged.isEmpty else { return nil }
        var marks = Set<UInt64>()
        for change in list.turns.flatMap(\.changes) where change.state == .kept {
            marks.formUnion(AIWords.marks(of: change.replace).subtracting(AIWords.marks(of: change.find)))
        }
        for record in StretchLedger.read(stretched) { marks.formUnion(AIWords.marks(of: record.text).subtracting(AIWords.marks(of: record.original))) }
        state.withLock { [marks] in $0.vaults[key] = (signature, marks) }
        return marks
    }

    private static func signature(_ url: URL) -> String {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return ([url] + inside.sorted { $0.path < $1.path }).map { file in
            let values = try? file.resourceValues(forKeys: keys)
            return "\(file.lastPathComponent) \(values?.fileSize ?? -1) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "\n") + "\n"
    }

    /// How much of the suggestions taken since `day` is still in their notes,
    /// from 0 to 1. Nil when there is nothing to tell it by. Reads the notes,
    /// so call it off the main thread.
    func kept(since day: Date, in vault: BaseVault) -> Double? {
        load()
        let entries = state.withLock { $0.entries }.filter { $0.isSuggestion && $0.at >= day && $0.note != nil }
        var texts: [String: Set<UInt64>?] = [:], there = 0, all = 0
        for entry in entries.suffix(2_000) {
            guard let note = entry.note, texts[note] != nil || texts.count < 200 else { continue }
            if texts[note] == nil {
                let text = (try? Data(contentsOf: vault.url(forRelativePath: note))).flatMap(WriterSources.text)
                texts[note] = .some(text.map(AIWords.marks))
            }
            // A note that is gone says nothing about its words.
            guard let now = texts[note] ?? nil else { continue }
            let marks = Self.marks(entry.marks)
            (there, all) = (there + marks.intersection(now).count, all + marks.count)
        }
        return all > 0 ? Double(there) / Double(all) : nil
    }

    // MARK: - Marks as bytes

    private static func data(_ marks: Set<UInt64>) -> Data {
        marks.sorted().reduce(into: Data()) { data, mark in withUnsafeBytes(of: mark.littleEndian) { data.append(contentsOf: $0) } }
    }

    private static func marks(_ data: Data) -> Set<UInt64> {
        let bytes = [UInt8](data)
        return Set(stride(from: 0, to: bytes.count - bytes.count % 8, by: 8).map { at in
            var mark: UInt64 = 0
            for byte in bytes[at..<(at + 8)].reversed() { mark = mark << 8 | UInt64(byte) }
            return mark
        })
    }
}
