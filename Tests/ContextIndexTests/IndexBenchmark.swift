import ContextDomain
import Darwin
import Foundation
import Testing
@testable import ContextIndex

/// How fast it is. Skipped unless asked for:
///
///     CONTEXT_INDEX_BENCH=10000 ./Scripts/test.sh -c release -Xswiftc -enable-testing --filter IndexBenchmark
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CONTEXT_INDEX_BENCH"] != nil))
struct IndexBenchmark {
    private func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e6 }

    /// "natural" uses 20,000 made-up words, some far more common than others,
    /// as in real text. "worst" uses 2,000 words that all start with "word".
    @Test(arguments: ["natural", "worst"]) func measure(kind: String) async throws {
        let count = Int(ProcessInfo.processInfo.environment["CONTEXT_INDEX_BENCH"] ?? "") ?? 10_000
        let parts = ["ka", "lo", "mi", "ter", "san", "pro", "ve", "ri", "con", "da", "ne", "stu", "bel", "for", "ga", "hu", "in", "jo", "qui", "ex"]
        let vocabulary = kind == "natural"
            ? (0..<20_000).map { n in [n % 20, n / 20 % 20, n / 400 % 20, n / 8_000].map { parts[$0] }.joined() }
            : (0..<2_000).map { "word\($0)" }
        var seed: UInt64 = 1
        func word(_ note: Int, _ place: Int) -> String {
            guard kind == "natural" else { return vocabulary[(note * 31 + place * 17) % vocabulary.count] }
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return vocabulary[min(Int(pow(Double(vocabulary.count), Double(seed >> 40) / Double(1 << 24))), vocabulary.count - 1)]
        }
        let vault = try TempVault()
        // 300 words a note, in folders of 500.
        for note in 0..<count {
            if note % 500 == 0 { try FileManager.default.createDirectory(at: vault.url("Folder \(note / 500)"), withIntermediateDirectories: true) }
            let words = (0..<300).map { word(note, $0) }.joined(separator: " ")
            try Data("---\nproject: P\(note % 40)\n---\n# Note \(note)\n\n\(words)\n".utf8).write(to: vault.url("Folder \(note / 500)/note-\(note).md"))
        }
        func time(_ name: String, _ body: () async throws -> Void) async throws {
            let began = cpu()
            let wall = try await ContinuousClock().measure(body)
            print(String(format: "bench %@ %@: %.2f s wall, %.1f ms CPU", kind, name, wall / .seconds(1), cpu() - began))
        }
        let store = vault.store()
        try await time("build") { try await store.rebuild() }
        try await time("scan, nothing changed") { try await store.rebuild() }
        try await time("100 saves, one by one") {
            for note in 0..<100 {
                try vault.write("Folder 0/note-\(note).md", "# Note \(note)\n\n" + (0..<300).map { word(note + 1, $0) }.joined(separator: " "))
                try await store.update(["Folder 0/note-\(note).md"])
            }
        }
        await store.close()
        let next = vault.store()
        try await time("first scan after a launch") { try await next.rebuild() }
        await next.close()
        let size = ["", "-wal"].reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: vault.index.path + $1)[.size] as? Int) ?? 0) }
        print("bench \(kind) size: \(size / 1_000_000) MB")

        let reader = vault.reader()
        _ = try await reader.search(query: "warm", includePrivate: true)
        // Thirty words, typed one letter at a time.
        let whole = (0..<30).map { vocabulary[(3 + $0 * $0 * 7) % vocabulary.count] }
        for includePrivate in [true, false] {
            var times: [(ms: Double, letters: Int)] = []
            for typed in whole {
                for letters in 1...typed.count {
                    let began = cpu()
                    _ = try await reader.search(query: String(typed.prefix(letters)), includePrivate: includePrivate)
                    times.append((cpu() - began, letters))
                }
            }
            func line(_ name: String, _ some: [Double]) {
                let sorted = some.sorted()
                print(String(format: "bench %@ %@ %@: p50 %.2f, p95 %.2f, max %.2f ms CPU", kind, includePrivate ? "person" : "AI", name,
                             sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted[sorted.count - 1]))
            }
            line("per letter", times.map(\.ms))
            for letters in 1...5 { line("\(letters) letters", times.filter { $0.letters == letters }.map(\.ms)) }
        }
        // The new AI-kind filter with an empty query, beside the recent
        // list it replaces for that job. Twenty calls each, so the CPU
        // time is above the noise.
        try await time("20x recent list") {
            for _ in 0..<20 { _ = try await reader.recentItems(includePrivate: true, limit: 200, calendar: Calendar(identifier: .gregorian)) }
        }
        try await time("20x AI kinds, empty query") {
            for _ in 0..<20 { _ = try await reader.aiItems(includePrivate: true, limit: 200) }
        }
        try await time("20x AI kinds, one word") {
            for _ in 0..<20 { _ = try await reader.search(query: "warm", includePrivate: true, aiKinds: [.prompt]) }
        }
    }
}
