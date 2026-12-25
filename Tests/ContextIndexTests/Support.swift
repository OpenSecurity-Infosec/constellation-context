import ContextDomain
import Darwin
import Foundation
@testable import ContextIndex

/// A vault and an index in a temporary folder, removed at the end.
final class TempVault: Sendable {
    let folder: URL
    let root: URL
    let index: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("context-index-\(UUID().uuidString)")
        root = folder.appendingPathComponent("vault")
        index = folder.appendingPathComponent("support/index.sqlite")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        // Some tests take permissions away.
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) ?? .init() { chmod(url.path, 0o700) }
        try? FileManager.default.removeItem(at: folder)
    }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func write(_ path: String, _ text: String, modified: Date? = nil) throws { try write(path, Data(text.utf8), modified: modified) }

    func write(_ path: String, _ data: Data, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url(path), options: .atomic)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url(path).path) }
    }

    /// Unlike `FileManager`, this also changes only the letter case.
    func rename(_ from: String, _ to: String) throws {
        guard Darwin.rename(url(from).path, url(to).path) == 0 else { throw POSIXError(.EIO) }
    }

    func store(registry: DocumentRegistry = .standard, readersVersion: Int = 1, patience: Duration = .seconds(3600)) -> IndexStore {
        IndexStore(databaseURL: index, vaultRoot: root, registry: registry, readersVersion: readersVersion, patience: patience)
    }

    func reader(registry: DocumentRegistry = .standard) -> IndexReader {
        IndexReader(databaseURL: index, vaultRoot: root, registry: registry, timeLimit: .seconds(3600))
    }

    /// Scanned once, and a reader for it.
    func built() async throws -> (IndexStore, IndexReader) {
        let store = store()
        try await store.rebuild()
        return (store, reader())
    }
}

extension IndexReader {
    func person(_ query: String) async throws -> [String] {
        try await search(query: query, includePrivate: true, limit: 200).map(\.path).sorted()
    }

    func ai(_ query: String) async throws -> [String] {
        try await search(query: query, includePrivate: false, limit: 200).map(\.path).sorted()
    }
}

/// Waits for a condition, never for a time. Gives up only after five minutes
/// and a hundred looks: on a busy Mac the looks are as rare as the turns of the
/// work waited for.
func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + .seconds(300)
    var looks = 0
    while ContinuousClock.now < end || looks < 100 {
        if try await condition() { return true }
        looks += 1
        try await Task.sleep(for: .milliseconds(30))
    }
    return false
}

extension Process {
    /// Instead of `waitUntilExit`, which needs a run loop and can wait for ever
    /// on one of Swift's shared threads, even for a program that has ended.
    func ended() async throws {
        while isRunning { try await Task.sleep(for: .milliseconds(20)) }
    }
}
