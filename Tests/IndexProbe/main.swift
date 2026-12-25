import ContextDomain
import ContextIndex
import Foundation

/// A second process for the index tests, and the benchmark:
///
///     index-probe rebuild <vault> <index>          scan, over and over until killed
///     index-probe search <vault> <index> <word> <count> <seconds>
///     index-probe bench <notes>                    run it from a release build
@main struct IndexProbe {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            switch args.first {
            case "rebuild" where args.count == 3: try await rebuild(args[1], args[2])
            case "search" where args.count == 6: try await search(args)
            case "bench" where args.count == 2: try await bench(Int(args[1]) ?? 10_000)
            default: fail("usage: index-probe rebuild | search | bench")
            }
        } catch { fail("failed: \(error)") }
    }

    static func fail(_ message: String) -> Never {
        print(message)
        exit(1)
    }

    static func rebuild(_ vault: String, _ index: String) async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        print("started")
        while true {
            // A new version number makes every file be read and stored again.
            let store = IndexStore(
                databaseURL: URL(fileURLWithPath: index), vaultRoot: URL(fileURLWithPath: vault), registry: .standard,
                readersVersion: Int.random(in: 2...1_000_000))
            print("scanned \(try await store.rebuild().indexed)")
            await store.close()
        }
    }

    /// Every search must find `count` files, for `seconds`.
    static func search(_ args: [String]) async throws {
        let reader = IndexReader(databaseURL: URL(fileURLWithPath: args[2]), vaultRoot: URL(fileURLWithPath: args[1]), registry: .standard)
        let end = Date().addingTimeInterval(Double(args[5]) ?? 1)
        var searches = 0
        while Date() < end {
            for includePrivate in [true, false] {
                let found = try await reader.search(query: args[3], includePrivate: includePrivate, limit: 200).count
                guard found == Int(args[4]) else { fail("found \(found) of \(args[4])") }
                searches += 1
            }
        }
        print("ok \(searches)")
    }

    // MARK: - Benchmark

    static func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e6 }

    static func bench(_ count: Int) async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("index-bench-\(UUID().uuidString)")
        let vault = folder.appendingPathComponent("vault"), index = folder.appendingPathComponent("index.sqlite")
        defer { try? fm.removeItem(at: folder) }
        // 300 words a note from 2,000, in folders of 500.
        for note in 0..<count {
            let place = vault.appendingPathComponent("Folder \(note / 500)")
            if note % 500 == 0 { try fm.createDirectory(at: place, withIntermediateDirectories: true) }
            let words = (0..<300).map { "word\((note * 31 + $0 * 17) % 2_000)" }.joined(separator: " ")
            try "---\nproject: P\(note % 40)\n---\n# Note \(note)\n\n\(words)\n"
                .write(to: place.appendingPathComponent("note-\(note).md"), atomically: false, encoding: .utf8)
        }
        let clock = ContinuousClock()
        func measure(_ name: String, _ body: () async throws -> Void) async throws {
            let began = cpu()
            let time = try await clock.measure(body)
            print("\(name): \(time.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2)))) wall, \(Int(cpu() - began)) ms CPU")
        }
        let store = IndexStore(databaseURL: index, vaultRoot: vault, registry: .standard)
        try await measure("build of \(count) notes") { try await store.rebuild() }
        try await measure("scan, nothing changed") { try await store.rebuild() }
        try await measure("one changed note") {
            try "# Changed\n".write(to: vault.appendingPathComponent("Folder 0/note-1.md"), atomically: true, encoding: .utf8)
            try await store.update(["Folder 0/note-1.md"])
        }
        await store.close()
        let next = IndexStore(databaseURL: index, vaultRoot: vault, registry: .standard)
        try await measure("first scan after a launch, with the check for damage") { try await next.rebuild() }
        await next.close()
        let size = ["", "-wal"].reduce(0) {
            $0 + ((try? fm.attributesOfItem(atPath: index.path + $1)[.size] as? Int) ?? 0)
        }
        print("size: \(size / 1_000_000) MB")

        let reader = IndexReader(databaseURL: index, vaultRoot: vault, registry: .standard)
        _ = try await reader.search(query: "warm", includePrivate: true)
        let words = (0..<200).map { "word\($0 * 13 % 2_000)" }
        for (name, queries, includePrivate) in [
            ("search, whole words", words, true),
            ("search for an AI, whole words", words, false),
            ("search as typed, w to word13", ["w", "wo", "wor", "word", "word1", "word13"], true),
            ("search in one project", words.map { "\($0) project:P7" }, true),
        ] {
            var times: [Double] = []
            for round in 0..<max(1, 200 / queries.count) {
                for query in queries {
                    let began = cpu()
                    _ = try await reader.search(query: query, includePrivate: includePrivate)
                    times.append(cpu() - began)
                    if round == 0, queries.count < 10 { print("  \(query): \(times[times.count - 1].formatted(.number.precision(.fractionLength(1)))) ms CPU") }
                }
            }
            times.sort()
            let p50 = times[times.count / 2], p95 = times[times.count * 95 / 100]
            print(String(format: "%@: p50 %.2f ms, p95 %.2f ms CPU", name, p50, p95))
        }
    }
}
