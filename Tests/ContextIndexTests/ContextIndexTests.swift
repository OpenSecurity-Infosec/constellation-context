import ContextIndex
import ContextSQLite
import Foundation
import Testing

@Suite struct ContextIndexTests {
    // MARK: - Helpers

    func tempVault() throws -> (vault: URL, dbURL: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-index-tests-\(UUID().uuidString)")
        let vault = root.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        return (vault, root.appendingPathComponent("index.sqlite"))
    }

    func write(_ vault: URL, _ rel: String, _ content: String, modified: Date? = nil) throws {
        let url = vault.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path(percentEncoded: false))
        }
    }

    func standardVault() async throws -> (vault: URL, store: ContextIndexStore) {
        let (vault, dbURL) = try tempVault()
        try write(vault, "Alpha.md", """
        ---
        project: Larkspur
        person: Priya
        status: open
        tags: [work]
        score: 7
        ---
        # Alpha

        The zebrafish migration plan. See [[Beta]] and [[Gamma]].
        """)
        try write(vault, "Beta.md", "# Beta\n\nAnother zebrafish note about tides.\n")
        try write(vault, "Zebrafish.md", "# Zebrafish\n\nPlain body.\n")
        try write(vault, "Zebrafish Rising.md", "# Zebrafish Rising\n\nPlain body.\n")
        try write(vault, "Secret.md", "---\nprivate: true\n---\n# Secret\n\nThe moonlitsecret word.\n")
        try write(vault, "Cafe.md", "# Cafe\n\nA café terrace at dawn.\n")
        try write(vault, "Scope.pdf", "%PDF-fake-bytes")
        try write(vault, "main.swift", "// swiftcodeword\nlet x = 1\n")
        let store = ContextIndexStore(databaseURL: dbURL)
        _ = try await store.rebuild(vaultRoot: vault)
        return (vault, store)
    }

    // MARK: - Search and order

    @Test func searchOrderExactThenPrefixThenBody() async throws {
        let (_, store) = try await standardVault()
        let hits = try await store.search(query: "zebrafish", includePrivate: false)
        #expect(hits.count == 4)
        #expect(hits.first?.path == "Zebrafish.md", "exact title first")
        #expect(hits.dropFirst().first?.path == "Zebrafish Rising.md", "title prefix second")
        #expect(Set(hits.map(\.path)).contains("Alpha.md"))
    }

    @Test func prefixAndDiacriticSearch() async throws {
        let (_, store) = try await standardVault()
        #expect(try await store.search(query: "zebra", includePrivate: false).map(\.path).contains("Alpha.md"))
        #expect(try await store.search(query: "cafe", includePrivate: false).map(\.path).contains("Cafe.md"))
        #expect(try await store.search(query: "café", includePrivate: false).map(\.path).contains("Cafe.md"))
    }

    @Test func snippetHasRangesNotBrackets() async throws {
        let (_, store) = try await standardVault()
        let hits = try await store.search(query: "zebrafish", includePrivate: false)
        let hit = try #require(hits.first { $0.path == "Alpha.md" })
        #expect(!hit.snippet.contains("\u{1}") && !hit.snippet.contains("\u{2}"),
                "snippet markers are stripped, not left in the text")
        #expect(!hit.matches.isEmpty)
        for match in hit.matches {
            let chars = Array(hit.snippet)
            let slice = String(chars[match.location..<(match.location + match.length)])
            #expect(slice.lowercased() == "zebrafish", "got \(slice)")
        }
    }

    @Test func filtersByPropertyAndType() async throws {
        let (_, store) = try await standardVault()
        #expect(try await store.search(query: "project:Larkspur", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.search(query: "person:priya", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.search(query: "status:open", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.search(query: "tag:work", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.search(query: "type:pdf", includePrivate: false).map(\.path) == ["Scope.pdf"])
        #expect(try await store.search(query: "zebrafish project:Larkspur", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.search(query: "type:code swiftcodeword", includePrivate: false).map(\.path) == ["main.swift"])
    }

    @Test func nonNoteIndexedByNameKindSize() async throws {
        let (_, store) = try await standardVault()
        let hits = try await store.search(query: "Scope", includePrivate: false)
        #expect(hits.map(\.path) == ["Scope.pdf"])
        #expect(hits.first?.item.kind == "pdf")
        #expect(hits.first?.item.size == 15)
    }

    @Test func hostileQueriesNeverThrow() async throws {
        let (_, store) = try await standardVault()
        for q in ["*", "NEAR", "-", "((", ")", "\"", "😀", "", " ", "a:b:c", "type:", "tag:",
                  "\"unterminated", "OR AND NOT", "***", "()", "project:", "café * ("] {
            _ = try await store.search(query: q, includePrivate: false)
            _ = try await store.search(query: q, includePrivate: true)
        }
        #expect(try await store.search(query: "", includePrivate: false).isEmpty)
        #expect(try await store.search(query: "*", includePrivate: false).isEmpty)
    }

    // MARK: - Privacy

    @Test func privateNotesExcludedUnlessIncluded() async throws {
        let (_, store) = try await standardVault()
        #expect(try await store.search(query: "moonlitsecret", includePrivate: false).isEmpty)
        #expect(try await store.search(query: "moonlitsecret", includePrivate: true).map(\.path) == ["Secret.md"])
        #expect(try await store.search(query: "type:note", includePrivate: false).map(\.path).contains("Secret.md") == false)
        let recentHidden = try await store.recentItems(includePrivate: false, calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(recentHidden.flatMap(\.items).map(\.path).contains("Secret.md") == false)
        let recentShown = try await store.recentItems(includePrivate: true, calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(recentShown.flatMap(\.items).map(\.path).contains("Secret.md"))
    }

    // MARK: - Exclusions

    @Test func dotFoldersClipboardAndSymlinksNeverIndexed() async throws {
        let (vault, dbURL) = try tempVault()
        try write(vault, ".obsidian/hidden.md", "# Hidden\n\nghostword one\n")
        try write(vault, ".trash/trashed.md", "# Trashed\n\nghostword two\n")
        try write(vault, ".context/state.md", "# State\n\nghostword three\n")
        try write(vault, "Clipboard/clip.md", "# Clip\n\nghostword four\n")
        try write(vault, "vis/.secret/inner.md", "# Inner\n\nghostword five\n")
        try write(vault, "Visible.md", "# Visible\n\nordinary body\n")
        let outside = vault.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).md")
        try "# Outside\n\nghostword six\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("linked.md"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("linkeddir"), withDestinationURL: vault.deletingLastPathComponent())
        let store = ContextIndexStore(databaseURL: dbURL)
        let stats = try await store.rebuild(vaultRoot: vault)
        #expect(stats.scanned == 1)
        #expect(try await store.search(query: "ghostword", includePrivate: true).isEmpty)
        #expect(try await store.search(query: "ordinary", includePrivate: true).map(\.path) == ["Visible.md"])
    }

    // MARK: - Recents, links, properties

    @Test func recentGrouping() async throws {
        let (vault, dbURL) = try tempVault()
        let tz = TimeZone(identifier: "America/New_York")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        cal.locale = Locale(identifier: "en_US")
        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
        }
        let now = date(2026, 12, 24, 12) // Thursday
        try write(vault, "Today.md", "# Today\n\nbody\n", modified: date(2026, 12, 24))
        try write(vault, "Yesterday.md", "# Yesterday\n\nbody\n", modified: date(2026, 12, 23))
        try write(vault, "Monday.md", "# Monday\n\nbody\n", modified: date(2026, 12, 21))
        try write(vault, "Old.md", "# Old\n\nbody\n", modified: date(2026, 11, 15))
        let store = ContextIndexStore(databaseURL: dbURL)
        _ = try await store.rebuild(vaultRoot: vault)
        let sections = try await store.recentItems(includePrivate: false, calendar: cal, timeZone: tz, now: now)
        #expect(sections.map(\.name) == ["Today", "Yesterday", "This week", "November 2026"])
        #expect(sections[0].items.map(\.path) == ["Today.md"])
        #expect(sections[2].items.map(\.path) == ["Monday.md"])
        // Opening the old note today moves it to Today.
        try await store.markOpened(path: "Old.md", at: date(2026, 12, 24, 11))
        let after = try await store.recentItems(includePrivate: false, calendar: cal, timeZone: tz, now: now)
        #expect(after.first?.name == "Today")
        #expect(after.first?.items.map(\.path).contains("Old.md") == true)
        #expect(after.first?.items.map(\.path).first == "Old.md", "most recently opened first in group")
    }

    @Test func linksInAndOut() async throws {
        let (vault, store) = try await standardVault()
        _ = vault
        #expect(try await store.linksOut(of: "Alpha.md", includePrivate: false) == ["Beta", "Gamma"])
        #expect(try await store.linksIn(to: "Beta.md", includePrivate: false) == ["Alpha.md"])
        #expect(try await store.linksIn(to: "Beta", includePrivate: false) == ["Alpha.md"])
        #expect(try await store.linksIn(to: "Missing.md", includePrivate: false).isEmpty)
    }

    @Test func itemsByProperty() async throws {
        let (_, store) = try await standardVault()
        #expect(try await store.items(property: "status", equals: "OPEN", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.items(property: "project", equals: "Larkspur", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.items(property: "score", equals: "7", includePrivate: false).map(\.path) == ["Alpha.md"])
        #expect(try await store.items(property: "status", equals: "fixed", includePrivate: false).isEmpty)
    }

    @Test func queryParserShapes() {
        let parsed = IndexQuery.parse("zebrafish project:Larkspur \"two words\" type:PDF")
        #expect(parsed.terms == ["zebrafish", "two words"])
        #expect(parsed.filters.map(\.key) == ["project", "type"])
        #expect(parsed.ftsMatchExpression == "\"zebrafish\"* \"two words\"*")
        #expect(IndexQuery.parse("\"a\"\"b\"").terms.first?.contains("a") == true)
    }

    // MARK: - Incremental life

    @Test func unchangedSkippedChangedAndRenamedHandled() async throws {
        let (vault, dbURL) = try tempVault()
        try write(vault, "One.md", "# One\n\nalphaword\n")
        try write(vault, "Two.md", "# Two\n\nbetaword\n")
        let store = ContextIndexStore(databaseURL: dbURL)
        let first = try await store.rebuild(vaultRoot: vault)
        #expect(first.indexed == 2 && first.scanned == 2)
        let second = try await store.rebuild(vaultRoot: vault)
        #expect(second.indexed == 0 && second.skippedUnchanged == 2)
        // Same size, different content, newer mtime: hash path reindexes.
        let oneURL = vault.appendingPathComponent("One.md")
        try "# One\n\ngammaword\n".write(to: oneURL, atomically: true, encoding: .utf8)
        let third = try await store.rebuild(vaultRoot: vault)
        #expect(third.indexed == 1)
        #expect(try await store.search(query: "alphaword", includePrivate: false).isEmpty)
        #expect(try await store.search(query: "gammaword", includePrivate: false).map(\.path) == ["One.md"])
        // Rename: old path removed, new path indexed.
        try FileManager.default.moveItem(at: oneURL, to: vault.appendingPathComponent("Uno.md"))
        let fourth = try await store.rebuild(vaultRoot: vault)
        #expect(fourth.removed == 1 && fourth.indexed == 1)
        #expect(try await store.search(query: "gammaword", includePrivate: false).map(\.path) == ["Uno.md"])
        // Per-path update and removal.
        try "# Uno\n\ndeltaword\n".write(to: vault.appendingPathComponent("Uno.md"), atomically: true, encoding: .utf8)
        #expect(try await store.indexFile(url: vault.appendingPathComponent("Uno.md"), vaultRoot: vault))
        #expect(try await store.search(query: "deltaword", includePrivate: false).map(\.path) == ["Uno.md"])
        #expect(try await store.removeFile(path: "Uno.md"))
        #expect(try await store.search(query: "deltaword", includePrivate: false).isEmpty)
    }

    @Test func deleteIndexReopenSameResults() async throws {
        let (vault, dbURL) = try tempVault()
        try write(vault, "Keep.md", "# Keep\n\npersistword\n")
        let store = ContextIndexStore(databaseURL: dbURL)
        _ = try await store.rebuild(vaultRoot: vault)
        let before = try await store.search(query: "persistword", includePrivate: false).map(\.path)
        await store.close()
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: dbURL.path(percentEncoded: false) + suffix)
        }
        let reopened = ContextIndexStore(databaseURL: dbURL)
        _ = try await reopened.rebuild(vaultRoot: vault)
        #expect(try await reopened.search(query: "persistword", includePrivate: false).map(\.path) == before)
    }

    @Test func damagedIndexRebuiltQuietlyAndOpenedPreserved() async throws {
        let (vault, dbURL) = try tempVault()
        try write(vault, "Keep.md", "# Keep\n\npersistword\n")
        let store = ContextIndexStore(databaseURL: dbURL)
        _ = try await store.rebuild(vaultRoot: vault)
        let openedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.markOpened(path: "Keep.md", at: openedAt)
        await store.close()
        // Pretend an older/newer schema version: rebuild must be
        // quiet and keep the opened time.
        let raw = try SQLiteDatabase(path: dbURL.path(percentEncoded: false))
        try raw.setUserVersion(999)
        raw.close()
        let reopened = ContextIndexStore(databaseURL: dbURL)
        _ = try await reopened.rebuild(vaultRoot: vault)
        let hits = try await reopened.search(query: "persistword", includePrivate: false)
        #expect(hits.map(\.path) == ["Keep.md"])
        #expect(hits.first?.item.opened == openedAt)
        await reopened.close()
        // Garbage bytes: still not fatal.
        try Data(repeating: 0xFF, count: 4096).write(to: dbURL)
        let third = ContextIndexStore(databaseURL: dbURL)
        _ = try await third.rebuild(vaultRoot: vault)
        #expect(try await third.search(query: "persistword", includePrivate: false).map(\.path) == ["Keep.md"])
    }

    @Test func watcherMakesChangeSearchableWithinTwoSeconds() async throws {
        let (vault, dbURL) = try tempVault()
        try write(vault, "Seed.md", "# Seed\n\nseedword\n")
        let store = ContextIndexStore(databaseURL: dbURL)
        _ = try await store.rebuild(vaultRoot: vault)
        let watcher = IndexWatcher(store: store, vaultRoot: vault)
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(nanoseconds: 300_000_000) // let the stream arm
        let started = Date()
        try write(vault, "Fresh.md", "# Fresh\n\nwatcherword\n")
        var found = false
        while Date().timeIntervalSince(started) < 2.0 {
            let hits = try await store.search(query: "watcherword", includePrivate: false)
            if !hits.isEmpty { found = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let elapsed = Date().timeIntervalSince(started)
        print("watcher latency: \(String(format: "%.3f", elapsed))s found=\(found)")
        #expect(found, "changed file searchable within 2 seconds (elapsed \(elapsed))")
    }
}
