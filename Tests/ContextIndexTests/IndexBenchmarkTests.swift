import ContextIndex
import Foundation
import Testing

/// Bench: 10,000 generated notes of 300 words. Prints build time,
/// search p50/p95 and index file size; limits are generous so this
/// stays a smoke guard, not a perf gate. Numbers from the last run
/// on the pilot's Mac are reported in the card's final message.
@Suite struct IndexBenchmarkTests {
    @Test func tenThousandNotes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-index-bench-\(UUID().uuidString)")
        let vault = root.appendingPathComponent("vault")
        let dbURL = root.appendingPathComponent("index.sqlite")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Deterministic pseudo-text: 300 distinct-ish words per note.
        let vocab = (0..<2000).map { "word\($0)" }
        func noteText(_ n: Int) -> String {
            var words: [String] = []
            words.reserveCapacity(300)
            for i in 0..<300 { words.append(vocab[(n * 31 + i * 17) % vocab.count]) }
            return "# Note \(n)\n\n" + words.joined(separator: " ") + "\n"
        }
        for n in 0..<10_000 {
            try noteText(n).write(
                to: vault.appendingPathComponent("note-\(n).md"),
                atomically: true, encoding: .utf8)
        }

        let store = ContextIndexStore(databaseURL: dbURL)
        let buildStart = Date()
        let stats = try await store.rebuild(vaultRoot: vault)
        let buildTime = Date().timeIntervalSince(buildStart)
        #expect(stats.indexed == 10_000)

        // Warm up, then time 100 searches.
        _ = try await store.search(query: "word42", includePrivate: false)
        var times: [Double] = []
        for i in 0..<100 {
            let start = Date()
            _ = try await store.search(query: "word\(i * 13 % 2000)", includePrivate: false)
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        times.sort()
        let p50 = times[times.count / 2]
        let p95 = times[min(times.count - 1, Int(Double(times.count) * 0.95))]

        var fileBytes: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            let path = dbURL.path(percentEncoded: false) + suffix
            if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                fileBytes += size.int64Value
            }
        }
        print("bench: build \(String(format: "%.2f", buildTime))s, search p50 \(String(format: "%.2f", p50))ms p95 \(String(format: "%.2f", p95))ms, index \(fileBytes / 1_000_000) MB")

        #expect(buildTime < 180, "build took \(buildTime)s")
        #expect(p95 < 2_000, "search p95 \(p95)ms")
    }
}
