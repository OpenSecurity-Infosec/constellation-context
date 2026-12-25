import ContextDomain
import Foundation
import Synchronization
import Testing
@testable import ContextIndex

/// Searching and listing, for the person.
@Suite struct ContextIndexTests {
    /// Holds the vault, which goes away with it.
    private struct Sample {
        let vault: TempVault
        let store: IndexStore
        let reader: IndexReader
    }

    private func sample() async throws -> Sample {
        let vault = try TempVault()
        try vault.write("Alpha.md", """
        ---
        Project: Larkspur
        person: Priya
        status: Open
        tags: [work, "#deep"]
        score: 7
        ---
        # Alpha

        The zebrafish migration plan. See [[Beta]] and ![[Gamma|the last]] and [[Beta#Part]].
        """)
        try vault.write("Beta.md", "# Beta\n\nAnother zebrafish note about tides.\n")
        try vault.write("Zebrafish.md", "# Zebrafish\n\nPlain body.\n")
        try vault.write("Zebrafish Rising.md", "# Zebrafish Rising\n\nPlain body.\n")
        try vault.write("Cafe.md", "# Cafe\n\nA café terrace at dawn.\n")
        try vault.write("Scope.pdf", "%PDF-fake-bytes")
        try vault.write("main.swift", "// swiftcodeword\nlet x = 1\n")
        let (store, reader) = try await vault.built()
        return Sample(vault: vault, store: store, reader: reader)
    }

    @Test func exactTitleThenTitleStartThenText() async throws {
        let sample = try await sample()
        let reader = sample.reader
        defer { withExtendedLifetime(sample) {} }
        let paths = try await reader.search(query: "zebrafish", includePrivate: true).map(\.path)
        #expect(paths.prefix(2) == ["Zebrafish.md", "Zebrafish Rising.md"])
        #expect(Set(paths.dropFirst(2)) == ["Alpha.md", "Beta.md"])
        #expect(try await reader.search(query: "zebrafish", includePrivate: true, limit: 1).map(\.path) == ["Zebrafish.md"])
        #expect(try await reader.search(query: "zebrafish", includePrivate: true, limit: -1).isEmpty)
    }

    @Test func startsOfWordsAndAccents() async throws {
        let sample = try await sample()
        let reader = sample.reader
        defer { withExtendedLifetime(sample) {} }
        #expect(try await reader.person("zebra tid") == ["Beta.md"])
        #expect(try await reader.person("cafe terrace") == ["Cafe.md"])
        #expect(try await reader.person("CAFÉ") == ["Cafe.md"])
        #expect(try await reader.person("\"migration pl\"") == ["Alpha.md"])
        #expect(try await reader.person("\"plan migration\"") == [])
    }

    @Test func snippetMarksTheWords() async throws {
        let sample = try await sample()
        let reader = sample.reader
        defer { withExtendedLifetime(sample) {} }
        let hits = try await reader.search(query: "zebrafish", includePrivate: true)
        let hit = try #require(hits.first { $0.path == "Alpha.md" })
        let characters = Array(hit.snippet)
        #expect(hit.matches.map { String(characters[$0.location..<($0.location + $0.length)]) } == ["zebrafish"])
        #expect(!hit.snippet.contains("\n"))
    }

    @Test func filters() async throws {
        let sample = try await sample()
        let reader = sample.reader
        defer { withExtendedLifetime(sample) {} }
        for query in ["project:larkspur", "person:PRIYA", "status:open", "tag:work", "tag:#deep", "zebrafish project:Larkspur"] {
            #expect(try await reader.person(query) == ["Alpha.md"], "\(query)")
        }
        #expect(try await reader.person("type:pdf") == ["Scope.pdf"])
        #expect(try await reader.person("type:code swiftcodeword") == ["main.swift"])
        #expect(try await reader.person("status:closed zebrafish").isEmpty)
        #expect(try await reader.items(property: "Status", equals: "OPEN", includePrivate: true).map(\.path) == ["Alpha.md"])
        #expect(try await reader.items(property: "score", equals: "7", includePrivate: true).map(\.path) == ["Alpha.md"])
    }

    @Test func hostileQueriesNeverThrow() async throws {
        let sample = try await sample()
        let reader = sample.reader
        defer { withExtendedLifetime(sample) {} }
        for query in ["*", "NEAR", "-", "((", ")", "\"", "😀", "", " ", "a:b:c", "type:", "\"unterminated", "OR AND NOT", "()",
                      "project:", "café * (", "a\u{0}b", "\u{301}", String(repeating: "word ", count: 5_000), "x' OR 1=1 --"] {
            _ = try await reader.search(query: query, includePrivate: true)
            _ = try await reader.search(query: query, includePrivate: false)
        }
        #expect(try await reader.person("").isEmpty)
        #expect(try await reader.person("*").isEmpty)
    }

    @Test func excludedPlacesAndLinksOutAreNeverIndexed() async throws {
        let vault = try TempVault()
        for path in [".obsidian/a.md", ".trash/b.md", ".context/c.md", "Clipboard/d.md", "Deep/.hidden/e.md"] {
            try vault.write(path, "ghostword\n")
        }
        try vault.write("Visible.md", "ghostword\n")
        let outside = vault.folder.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("ghostword".utf8).write(to: outside.appendingPathComponent("o.md"))
        try FileManager.default.createSymbolicLink(at: vault.url("link.md"), withDestinationURL: outside.appendingPathComponent("o.md"))
        try FileManager.default.createSymbolicLink(at: vault.url("linked"), withDestinationURL: outside)
        let (store, reader) = try await vault.built()
        #expect(try await reader.person("ghostword") == ["Visible.md"])
        try await store.update([".trash/b.md", "Clipboard/d.md", "link.md", "linked", "linked/o.md"])
        #expect(try await reader.person("ghostword") == ["Visible.md"])
    }

    /// The index may sit in the vault. Someone's own `index.sqlite` is theirs.
    @Test func onlyItsOwnFileIsLeftOut() async throws {
        let vault = try TempVault()
        try vault.write("Data/index.sqlite", "SQLite format 3\0")
        let index = vault.url("index.sqlite")
        let store = IndexStore(databaseURL: index, vaultRoot: vault.root, registry: .standard)
        try await store.rebuild()
        try await store.rebuild()
        let reader = IndexReader(databaseURL: index, vaultRoot: vault.root, registry: .standard, timeLimit: .seconds(3600))
        #expect(try await reader.person("index") == ["Data/index.sqlite"])
    }

    @Test func recentSections() async throws {
        let vault = try TempVault()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        calendar.locale = Locale(identifier: "en_US")
        func date(_ month: Int, _ day: Int, _ hour: Int = 9) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
        }
        for (name, day) in [("Today", try date(12, 24)), ("Yesterday", try date(12, 23)), ("Monday", try date(12, 21)), ("Old", try date(11, 15))] {
            try vault.write("\(name).md", "# \(name)\n", modified: day)
        }
        let (store, reader) = try await vault.built()
        let now = try date(12, 24, 12)
        let sections = try await reader.recentItems(includePrivate: true, calendar: calendar, now: now)
        #expect(sections.map(\.name) == ["Today", "Yesterday", "This week", "November 2026"])
        try await store.markOpened(path: "Old.md", at: try date(12, 24, 11))
        let after = try await reader.recentItems(includePrivate: true, calendar: calendar, now: now)
        #expect(after.first?.items.map(\.path) == ["Old.md", "Today.md"])
    }

    /// One or two letters: names by how they start, the text by whole words.
    @Test(arguments: [true, false]) func shortWords(includePrivate: Bool) async throws {
        let vault = try TempVault()
        try vault.write("Qipan.md", "# Something\n\ntext\n")
        try vault.write("b.md", "# Qigong\n\ntext\n")
        try vault.write("c.md", "# Other\n\nmy qi is low\n")
        try vault.write("d.md", "# Other\n\nqibla only\n")
        try vault.write("e.md", "# Other\n\n東京都 計画\n")
        let (_, reader) = try await vault.built()
        let hits = try await reader.search(query: "qi", includePrivate: includePrivate)
        #expect(Set(hits.map(\.path)) == ["Qipan.md", "b.md", "c.md"] && hits.first?.path == "b.md")
        #expect(hits.first { $0.path == "c.md" }?.matches.count == 1)
        #expect(try await reader.search(query: "東京", includePrivate: includePrivate).map(\.path) == ["e.md"])
        #expect(try await reader.search(query: "qi low", includePrivate: includePrivate).map(\.path) == ["c.md"])
    }

    /// Stopped by cancelling the task. Without that it would never end.
    @Test(.timeLimit(.minutes(60))) func aQueryNoLongerWantedStops() async throws {
        let vault = try TempVault()
        try vault.write("a.md", "aword\n")
        let (_, reader) = try await vault.built()
        let isRunning = Mutex(false)
        let endless = Task {
            try await reader.call { call in
                try await reader.read(call) { db in
                    isRunning.withLock { $0 = true }
                    return try db.query("WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT count(*) FROM n").count
                }
            }
        }
        #expect(try await eventually { isRunning.withLock { $0 } })
        // A search that waits for its turn is cancelled first and stops nothing.
        let next = Task { try await reader.person("aword") }
        try await Task.sleep(for: .milliseconds(100))
        endless.cancel()
        await #expect(throws: CancellationError.self) { try await endless.value }
        #expect(try await next.value == ["a.md"])
    }

    @Test func links() async throws {
        let sample = try await sample()
        let reader = sample.reader
        defer { withExtendedLifetime(sample) {} }
        for includePrivate in [true, false] {
            #expect(try await reader.linksOut(of: "Alpha.md", includePrivate: includePrivate) == ["Beta", "Gamma"])
            #expect(try await reader.linksIn(to: "Beta.md", includePrivate: includePrivate) == ["Alpha.md"])
            #expect(try await reader.linksIn(to: "Missing.md", includePrivate: includePrivate).isEmpty)
        }
    }

    // MARK: - Any kind of file

    private struct FakePDFReader: DocumentReader {
        let formats: Set<DocumentFormat> = [.pdf]
        func passages(of file: DocumentFile) async throws -> [Passage] {
            [Passage(id: Passage.id("p", 1, 1), text: "firstpageword", place: "Page 1"),
             Passage(id: Passage.id("p", 2, 1), text: "secondpageword", place: "Page 2")]
        }
    }

    /// A reader added later reads what was listed by name until then.
    @Test func passagesOfAnyKindAndANewReader() async throws {
        let sample = try await sample()
        let (vault, store, reader) = (sample.vault, sample.store, sample.reader)
        #expect(try await reader.person("secondpageword").isEmpty)
        await store.close()
        let registry = DocumentRegistry.standard.adding(FakePDFReader())
        let next = vault.store(registry: registry, readersVersion: 2)
        #expect(try await next.rebuild().skippedUnchanged == 0)
        let hits = try await vault.reader(registry: registry).search(query: "secondpageword", includePrivate: false)
        #expect(hits.map(\.path) == ["Scope.pdf"])
        #expect(hits.first?.snippet == "firstpageword secondpageword")
        #expect(try await next.rebuild().indexed == 0)
    }

    @Test func tooLargeIsFoundByNameOnly() async throws {
        let vault = try TempVault()
        try vault.write("Huge.txt", String(repeating: "hugeword ", count: IndexExtractor.largestText / 9 + 1))
        let (_, reader) = try await vault.built()
        #expect(try await reader.person("hugeword").isEmpty)
        #expect(try await reader.person("Huge") == ["Huge.txt"])
        #expect(try await reader.ai("Huge").isEmpty, "nobody checked whether it is private")
    }

    // MARK: - Keeping up

    @Test func readsOnlyWhatChanged() async throws {
        let vault = try TempVault()
        try vault.write("One.md", "# One\n\nalphaword\n")
        try vault.write("Two.md", "# Two\n\nbetaword\n")
        let (store, reader) = try await vault.built()
        let again = try await store.rebuild()
        #expect(again.indexed == 0 && again.skippedUnchanged == 2)
        // The same size, and the old modification date put back.
        let before = try FileManager.default.attributesOfItem(atPath: vault.url("One.md").path)[.modificationDate] as? Date
        try vault.write("One.md", "# One\n\ngammaword\n", modified: before)
        #expect(try await store.rebuild().indexed == 1)
        #expect(try await reader.person("gammaword") == ["One.md"])
        #expect(try await reader.person("alphaword").isEmpty)
        try FileManager.default.removeItem(at: vault.url("One.md"))
        #expect(try await store.update(["One.md"]).removed == 1)
        #expect(try await reader.person("gammaword").isEmpty)
    }

    @Test func deletedIndexGivesTheSameResults() async throws {
        let sample = try await sample()
        let (vault, store, reader) = (sample.vault, sample.store, sample.reader)
        let before = try await reader.search(query: "zebrafish", includePrivate: true)
        // While both have it open.
        for suffix in IndexFile.suffixes { try? FileManager.default.removeItem(atPath: vault.index.path + suffix) }
        await #expect(throws: IndexError.noIndex) { try await reader.person("zebrafish") }
        try await store.rebuild()
        #expect(try await reader.search(query: "zebrafish", includePrivate: true) == before)
    }
}

@Suite struct TextMatcherTests {
    private func marked(_ query: String, _ text: String) -> [String] {
        let snippet = TextMatcher(terms: IndexQuery.parse(query).terms).snippet(of: text)
        let characters = Array(snippet.text)
        return snippet.matches.map { String(characters[$0.location..<($0.location + $0.length)]) }
    }

    @Test func words() {
        #expect(marked("cafe", "Le CAFÉ, cafés, decaf") == ["CAFÉ", "cafés"])
        #expect(marked("naïve", "nai\u{308}ve naive") == ["nai\u{308}ve", "naive"])
        #expect(marked("\"big plan\"", "a big planet, big old plan") == ["big planet"])
        #expect(marked("foo-bar", "foo bar / foo.bars / foobar") == ["foo bar", "foo.bars"])
        #expect(marked("мир", "Привет, Мир 👋🏽 мира") == ["Мир", "мира"])
        #expect(TextMatcher(terms: ["😀", "-"]).isEmpty)
        #expect(TextMatcher(terms: ["abc\"b*", "xy"]).ftsExpression == "\"abc b\"* AND ({title name} : \"xy\"* OR \"xy\")")
        #expect(TextMatcher.folded("  Zoë’s: Café! ") == "zoe s cafe")
    }

    @Test func snippetIsShortAndSkipsFrontMatter() {
        let text = "---\nstatus: open\n---\n" + String(repeating: "filler words here\n", count: 200) + "the needle sits here " + String(repeating: "after ", count: 100)
        let snippet = TextMatcher(terms: ["needle"]).snippet(of: text).text
        #expect(snippet.hasPrefix("…") && snippet.hasSuffix("…") && snippet.contains("the needle sits here") && snippet.count < 200)
        #expect(TextMatcher(terms: ["absent"]).snippet(of: text).text.hasPrefix("filler words"))
        #expect(TextMatcher(terms: ["open"]).snippet(of: text).text.contains("status: open"))
        #expect(TextMatcher(terms: ["x"]).snippet(of: "").text.isEmpty)
    }

    @Test func queryParts() {
        let query = IndexQuery.parse("zebrafish Project:Larkspur \"two words\" type:PDF http://x")
        #expect(query.terms == ["zebrafish", "two words", "http://x"])
        #expect(query.filters.map(\.key) == ["project", "type"])
    }
}
