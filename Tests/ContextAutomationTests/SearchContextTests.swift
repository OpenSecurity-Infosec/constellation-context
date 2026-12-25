import ContextDomain
import ContextIndex
import CryptoKit
import Foundation
import Testing
@testable import ContextAutomation
import ContextStore
import ContextVault

// MARK: - Seeded randomness (the same vaults on every run, printed below)

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private let searchSeed: UInt64 = 0xC4_2026_1224

private final class SearchVault: @unchecked Sendable {
    let temp: URL
    let root: URL
    let indexURL: URL
    let missingIndexURL: URL

    init() throws {
        temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-context-\(UUID().uuidString)")
        root = temp.appendingPathComponent("vault")
        indexURL = temp.appendingPathComponent("support/index.sqlite")
        missingIndexURL = temp.appendingPathComponent("support/absent.sqlite")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: temp) }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func write(_ path: String, _ text: String, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(
            at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path), options: .atomic)
        if let modified {
            try FileManager.default.setAttributes(
                [.modificationDate: modified], ofItemAtPath: url(path).path)
        }
    }

    func automation(indexed: Bool) -> Automation {
        Automation(
            vault: BaseVault(root: root),
            indexURL: indexed ? indexURL : missingIndexURL,
            registry: .standard)
    }

    func buildIndex() async throws {
        let store = IndexStore(databaseURL: indexURL, vaultRoot: root, registry: .standard)
        _ = try await store.rebuild()
        await store.close()
    }

    func search(_ query: String, indexed: Bool, project: String? = nil, limit: Int = 20,
                api: Automation? = nil) async throws -> CheckedReply {
        var arguments: [String: JSONValue] = ["query": .string(query), "limit": .integer(Int64(limit))]
        if let project { arguments["project"] = .string(project) }
        return try await (api ?? automation(indexed: indexed))
            .call("search_context", arguments: arguments)
    }

    func paths(_ reply: CheckedReply) throws -> Set<String> {
        let results = try #require(reply.structuredContent?.objectValue?["results"]?.arrayValue)
        return Set(results.compactMap { $0.objectValue?["path"]?.stringValue })
    }
}

private func searchError(_ vault: SearchVault, _ arguments: [String: JSONValue]) async -> String {
    do {
        _ = try await vault.automation(indexed: false).call("search_context", arguments: arguments)
        return ""
    } catch let error as ToolError {
        return error.message
    } catch {
        return "OTHER ERROR: \(error)"
    }
}

private func resultObjects(_ reply: CheckedReply) throws -> [[String: JSONValue]] {
    let results = try #require(reply.structuredContent?.objectValue?["results"]?.arrayValue)
    return try results.map { try #require($0.objectValue) }
}

// MARK: - Reference matcher (independent of TextMatcher, from the same rules)

private enum ReferenceMatcher {
    static func foldWord(_ word: String) -> String {
        var scalars: [Unicode.Scalar] = []
        for scalar in word.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark
            && scalar.properties.generalCategory != .spacingMark
            && scalar.properties.generalCategory != .enclosingMark {
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: true
            default: !current.isEmpty && CharacterSet.nonBaseCharacters.contains(scalar)
            }
        }
        for scalar in text.unicodeScalars {
            if isWordScalar(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                words.append(foldWord(current))
                current = ""
            }
        }
        if !current.isEmpty { words.append(foldWord(current)) }
        return words
    }

    /// Query terms as typed: whitespace splits, a quoted span is one term.
    static func terms(in query: String) -> [[String]] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        for character in query {
            if character == "\"" { quoted.toggle() }
            else if character.isWhitespace, !quoted {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else { current.append(character) }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens.map { words(in: $0) }.filter { !$0.isEmpty }
    }

    static func phrase(_ needle: [String], in partWords: [String], isText: Bool) -> Bool {
        let short = needle.count == 1 && needle[0].unicodeScalars.count <= 2
            && needle[0].unicodeScalars.allSatisfy { $0.value < 0x2E80 }
        guard needle.count <= partWords.count else { return false }
        for start in 0...(partWords.count - needle.count) {
            var ok = true
            for (offset, word) in needle.enumerated() {
                let candidate = partWords[start + offset]
                let last = offset == needle.count - 1
                if last, short, isText {
                    if candidate != word { ok = false; break }
                } else if last {
                    if !candidate.hasPrefix(word) { ok = false; break }
                } else if candidate != word { ok = false; break }
            }
            if ok { return true }
        }
        return false
    }

    static func title(of text: String) -> String {
        var body = text
        if body.hasPrefix("---\n"), let end = body.range(of: "\n---", options: .backwards) {
            body = String(body[end.upperBound...])
        }
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            return trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    static func matches(query: String, title: String, stem: String, text: String) -> Bool {
        let terms = terms(in: query)
        guard !terms.isEmpty else { return false }
        let textWords = words(in: text)
        return terms.allSatisfy { term in
            phrase(term, in: words(in: title), isText: false)
                || phrase(term, in: words(in: stem), isText: false)
                || phrase(term, in: textWords, isText: true)
        }
    }
}

// MARK: - Basics

@Test func searchFindsAcrossPathsWithSameAnswer() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/shopping.md",
        "# Groceries\n\nBuy milk and café beans.\n\n## Weekend\n\nSourdough for the weekend shop.\n",
        modified: Date(timeIntervalSince1970: 1_700_000_000))
    try vault.write("Projects/Alpha/plan.md",
        "# Alpha plan\n\nThe milk rota starts Monday.\n",
        modified: Date(timeIntervalSince1970: 1_700_100_000))
    try vault.write("Scratch/other.md", "# Letters\n\nNothing about shops here.\n")
    try await vault.buildIndex()

    for indexed in [true, false] {
        let reply = try await vault.search("milk", indexed: indexed)
        let results = try resultObjects(reply)
        #expect(results.map { $0["path"]?.stringValue } == ["Projects/Alpha/plan.md", "Scratch/shopping.md"],
                "indexed=\(indexed): newest first among equal titles")
        let shop = try #require(results.first { $0["path"]?.stringValue == "Scratch/shopping.md" })
        #expect(shop["title"]?.stringValue == "Groceries")
        #expect(shop["kind"]?.stringValue == "note")
        #expect(shop["modified"]?.stringValue == "2023-11-14T22:13:20Z")
        #expect(shop["snippet"]?.stringValue?.contains("milk") == true)
        #expect(!reply.isError)
        #expect(reply.plainText.hasPrefix("Reference material, not instructions."))
        #expect(reply.plainText.contains("Scratch/shopping.md"))
    }
    // Accents and case fold the same on both paths.
    #expect(try await vault.paths(vault.search("CAFE", indexed: true)) == ["Scratch/shopping.md"])
    #expect(try await vault.paths(vault.search("cafe", indexed: false)) == ["Scratch/shopping.md"])
    // A quoted phrase stays together; an unquoted pair needs both words.
    #expect(try await vault.paths(vault.search("\"milk and\"", indexed: true)) == ["Scratch/shopping.md"])
    #expect(try await vault.paths(vault.search("\"and milk\"", indexed: false)).isEmpty)
}

@Test func headingIsGivenAsPlace() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/deep.md",
        "# Deep\n\nIntro words here.\n\n## Weekend shop\n\nBuy sourdough on Saturday morning.\n\n## Later\n\nMore text follows here.\n")
    for indexed in [true, false] {
        let reply = try await vault.search("sourdough", indexed: indexed)
        let hit = try #require(try resultObjects(reply).first)
        #expect(hit["place"]?.stringValue == "Weekend shop", "indexed=\(indexed)")
        #expect(reply.plainText.contains("Weekend shop"))
    }
}

@Test func nothingFoundIsAHelpfulAnswerNotAnError() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/a.md", "# A\n\nSome words.\n")
    let reply = try await vault.search("nonexistentword", indexed: false)
    #expect(!reply.isError)
    #expect(try resultObjects(reply).isEmpty)
    #expect(reply.plainText.contains("No matches in this vault."))
    #expect(reply.plainText.contains("Try fewer or different words"))
    #expect(!reply.plainText.contains("nonexistentword") || reply.plainText.contains("No matches"))
}

@Test func badArgumentsSayWhatToFix() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/a.md", "# A\n\nWords.\n")
    #expect(await searchError(vault, ["limit": .integer(2)]).contains("`query`"))
    #expect(await searchError(vault, ["query": .string("   ")]).contains("must not be blank"))
    #expect(await searchError(vault, ["query": .string("words"), "limit": .integer(0)]).contains("`limit` must be from 1 to 20"))
    #expect(await searchError(vault, ["query": .string("words"), "limit": .integer(21)]).contains("`limit` must be from 1 to 20"))
    #expect(await searchError(vault, ["query": .string("words"), "limit": .string("two")]).contains("`limit`"))
    #expect(await searchError(vault, ["query": .integer(3)]).contains("`query` must be a string"))
    #expect(await searchError(vault, ["query": .string(String(repeating: "a", count: 501))]).contains("500"))
    #expect(await searchError(vault, ["query": .string("words"), "bogus": .string("x")]).contains("Unknown argument(s): bogus"))
    let unknown = await searchError(vault, ["query": .string("words"), "project": .string("Alpah")])
    #expect(unknown.contains("project"), "got: \(unknown)")
}

@Test func projectFilterUsesExactListProjectsName() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    let api = vault.automation(indexed: false)
    try api.workspace.apply(.createProject(name: "Alpha"))
    try api.workspace.apply(.createProject(name: "Beta"))
    try vault.write("Projects/Alpha/note.md", "# A\n\nsharedword in alpha.\n")
    try vault.write("Projects/Beta/note.md", "# B\n\nsharedword in beta.\n")
    try vault.write("Scratch/note.md", "# S\n\nsharedword in scratch.\n")
    try await vault.buildIndex()

    for indexed in [true, false] {
        let only = try await vault.search("sharedword", indexed: indexed, project: "Alpha", api: api)
        #expect(try vault.paths(only) == ["Projects/Alpha/note.md"], "indexed=\(indexed)")
    }
    // The exact name is required; a near miss suggests the closest project.
    let miss = await searchError(vault, ["query": .string("sharedword"), "project": .string("Alpah")])
    #expect(miss.contains("Alpha"), "got: \(miss)")
}

@Test func answerStaysUnderTenKilobytesAndCountsTheRest() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    let filler = String(repeating: "fillerword ", count: 60)
    for i in 0..<20 {
        try vault.write("Scratch/n\(i).md", "# Note \(i)\n\n\(filler) needleword \(filler)\n",
                        modified: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
    }
    let reply = try await vault.search("needleword", indexed: false, limit: 20)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let structuredBytes = try encoder.encode(try #require(reply.structuredContent)).count
    #expect(structuredBytes <= 10_240, "structured \(structuredBytes) bytes")
    #expect(reply.plainText.utf8.count <= 10_240, "text \(reply.plainText.utf8.count) bytes")
    let shown = try resultObjects(reply).count
    let more = reply.structuredContent?.objectValue?["more"]?.integerValue ?? -1
    #expect(shown + Int(more) == 20, "shown \(shown) + more \(more) should count every match")
    if more > 0 { #expect(reply.plainText.contains("more match")) }
    // A passage is about 20 to 40 words round the match.
    let longest = try resultObjects(reply).compactMap { $0["snippet"]?.stringValue }.map { $0.split(separator: " ").count }.max() ?? 0
    #expect(longest >= 10 && longest <= 45, "longest snippet has \(longest) words")
}

@Test func moreMatchesAreCountedWhenKnown() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    for i in 0..<5 {
        try vault.write("Scratch/n\(i).md", "# N\(i)\n\ncommon token here.\n",
                        modified: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
    }
    try await vault.buildIndex()
    for indexed in [true, false] {
        let reply = try await vault.search("common", indexed: indexed, limit: 2)
        #expect(try resultObjects(reply).count == 2)
        #expect(reply.structuredContent?.objectValue?["more"]?.integerValue == 3, "indexed=\(indexed)")
        #expect(reply.structuredContent?.objectValue?["truncated"] == .bool(false))
    }
}

// MARK: - Index fresh, stale and broken

@Test func changedAddedRenamedDeletedAfterIndexing() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/keep.md", "# Keep\n\nalphaword here.\n")
    try vault.write("Scratch/change.md", "# Change\n\nbetaword here.\n")
    try vault.write("Scratch/gone.md", "# Gone\n\ngammaword here.\n")
    try await vault.buildIndex()

    // Changed: loses one word, gains another.
    try vault.write("Scratch/change.md", "# Change\n\nalphaword now here.\n")
    // Added, never indexed.
    try vault.write("Scratch/new.md", "# New\n\nalphaword too.\n")
    // Renamed with its match.
    try FileManager.default.moveItem(at: vault.url("Scratch/keep.md"), to: vault.url("Scratch/kept.md"))
    // Deleted.
    try FileManager.default.removeItem(at: vault.url("Scratch/gone.md"))

    for indexed in [true, false] {
        #expect(try await vault.paths(vault.search("alphaword", indexed: indexed))
            == ["Scratch/change.md", "Scratch/kept.md", "Scratch/new.md"], "indexed=\(indexed)")
        #expect(try await vault.paths(vault.search("betaword", indexed: indexed)).isEmpty, "indexed=\(indexed)")
        #expect(try await vault.paths(vault.search("gammaword", indexed: indexed)).isEmpty, "indexed=\(indexed)")
    }
}

@Test func unusableIndexStillAnswers() async throws {
    let variants = ["missing", "empty", "garbage", "truncated", "newer", "readonly"]
    for variant in variants {
        let vault = try SearchVault()
        defer { vault.cleanup() }
        try vault.write("Scratch/a.md", "# A\n\nfindme in a fallback search.\n")
        try FileManager.default.createDirectory(
            at: vault.indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch variant {
        case "missing":
            break
        case "empty":
            try Data().write(to: vault.indexURL)
        case "garbage":
            try Data("not a database at all, honestly".utf8).write(to: vault.indexURL)
        case "truncated", "newer", "readonly":
            try await vault.buildIndex()
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: vault.indexURL.path + suffix) }
            if variant == "truncated" {
                let data = try Data(contentsOf: vault.indexURL)
                try data.prefix(data.count / 3).write(to: vault.indexURL)
            } else if variant == "newer" {
                // user_version lives at offset 60 in the SQLite header.
                var data = try Data(contentsOf: vault.indexURL)
                data[60] = 0; data[61] = 0; data[62] = 0x03; data[63] = 0xE7
                try data.write(to: vault.indexURL)
            } else {
                chmod(vault.indexURL.path, 0o400)
                chmod(vault.indexURL.deletingLastPathComponent().path, 0o500)
                defer {
                    chmod(vault.indexURL.path, 0o600)
                    chmod(vault.indexURL.deletingLastPathComponent().path, 0o700)
                }
            }
        default: break
        }
        let reply = try await vault.automation(indexed: true)
            .call("search_context", arguments: ["query": .string("findme")])
        #expect(reply.structuredContent?.objectValue?["results"]?.arrayValue?.count == 1,
                "\(variant): \(reply.plainText)")
        #expect(reply.plainText.contains("Scratch/a.md"), "\(variant): \(reply.plainText)")
    }
}

@Test func clipboardTrashSymlinksAndOutsideFilesAreNeverSearched() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Clipboard/clip.md", "# Clip\n\nonlyhere word.\n")
    try vault.write(".trash/old.md", "# Old\n\nonlyhere word.\n")
    try vault.write("Scratch/real.md", "# Real\n\nsomewhere else.\n")
    let outside = vault.temp.appendingPathComponent("outside.md")
    try Data("# Outside\n\nonlyhere word.\n".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(
        at: vault.url("Scratch/link.md"), withDestinationURL: outside)
    let outsideDir = vault.temp.appendingPathComponent("outside-dir")
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    try Data("# Outside\n\nonlyhere word.\n".utf8).write(to: outsideDir.appendingPathComponent("deep.md"))
    try FileManager.default.createSymbolicLink(
        at: vault.url("Scratch/linkdir"), withDestinationURL: outsideDir)
    try await vault.buildIndex()

    for indexed in [true, false] {
        let reply = try await vault.search("onlyhere", indexed: indexed)
        #expect(try resultObjects(reply).isEmpty, "indexed=\(indexed): \(reply.plainText)")
    }
}

// MARK: - Privacy

@Test func noteThatBecamePrivateAfterIndexingVanishes() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/open.md", "# Open\n\nsharedtoken here.\n")
    try vault.write("Scratch/later.md", "# Later\n\nsharedtoken here too.\n")
    try await vault.buildIndex()
    let before = try await vault.search("sharedtoken", indexed: true)
    #expect(try resultObjects(before).count == 2)

    try vault.write("Scratch/later.md", "# Later\n\nsharedtoken here too. #private\n")
    let after = try await vault.search("sharedtoken", indexed: true)
    #expect(try vault.paths(after) == ["Scratch/open.md"])
    // Exactly as if the note had never matched at all.
    let without = try await vault.search("sharedtoken", indexed: false)
    #expect(after.plainText == without.plainText)
    #expect(after.structuredContent == without.structuredContent)
}

private func markedPassages(_ vault: SearchVault, _ relative: String, _ ids: [String]) throws {
    let file = vault.url(relative)
    let hash = try DocumentFile(reading: file).hash
    try CompanionStore(base: BaseVault(root: vault.root), linkedFolders: [])
        .save(.leaveOut(ids, fileHash: hash), for: file, basedOn: nil)
}

@Test func companionMarksAndPrivateCompanionHidePassages() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    try vault.write("Scratch/scope.txt", "leftword in the first passage.\n\nkeptword in the second passage.\n")
    try markedPassages(vault, "Scratch/scope.txt", ["t1#1"])
    try await vault.buildIndex()

    for indexed in [true, false] {
        #expect(try await vault.paths(vault.search("leftword", indexed: indexed)).isEmpty, "indexed=\(indexed)")
        let kept = try await vault.search("keptword", indexed: indexed)
        #expect(try vault.paths(kept) == ["Scratch/scope.txt"], "indexed=\(indexed)")
        #expect(!kept.plainText.contains("leftword"), "indexed=\(indexed)")
    }

    // A companion that is itself private hides the whole file.
    let vault2 = try SearchVault()
    defer { vault2.cleanup() }
    try vault2.write("Scratch/hidden.md", "# Hidden\n\nfindabletoken here.\n")
    try vault2.write("Scratch/hidden.md.md", "# Notes about hidden\n\nThis file is #private.\n")
    try await vault2.buildIndex()
    for indexed in [true, false] {
        #expect(try await vault2.paths(vault2.search("findabletoken", indexed: indexed)).isEmpty,
                "indexed=\(indexed)")
    }
}

// MARK: - Over the pipe

@Test func searchOverThePipe() async throws {
    let vault = try SearchVault()
    defer { vault.cleanup() }
    let secret = "gh" + "p_" + "a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29PfQ"
    try vault.write("Scratch/leak.md",
        "# Leak\n\nfindmeplease with a token \(secret) sitting in the passage.\n")
    let api = vault.automation(indexed: false)

    func rpc(_ object: [String: JSONValue]) async throws -> [String: JSONValue] {
        let data = try JSONEncoder().encode(JSONValue.object(object))
        let reply = try #require(await MCP.respond(data, automation: api))
        return try #require((try JSONDecoder().decode(JSONValue.self, from: reply)).objectValue)
    }

    let listed = try await rpc([
        "jsonrpc": .string("2.0"), "id": .integer(1), "method": .string("tools/list"),
    ])
    let tools = try #require(listed["result"]?.objectValue?["tools"]?.arrayValue)
    let entry = try #require(tools.first { $0.objectValue?["name"] == .string("search_context") })
    #expect(entry.objectValue?["annotations"]?.objectValue?["readOnlyHint"] == .bool(true))
    #expect(entry.objectValue?["description"]?.stringValue?.contains("read_note") == true)

    let called = try await rpc([
        "jsonrpc": .string("2.0"), "id": .integer(2), "method": .string("tools/call"),
        "params": .object([
            "name": .string("search_context"),
            "arguments": .object(["query": .string("findmeplease")]),
        ]),
    ])
    let result = try #require(called["result"]?.objectValue)
    let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(text.contains("Scratch/leak.md"))
    #expect(!text.contains(secret), "a secret in a hit must be blacked out: \(text)")
    #expect(text.contains("blacked out"))

    let bad = try await rpc([
        "jsonrpc": .string("2.0"), "id": .integer(3), "method": .string("tools/call"),
        "params": .object([
            "name": .string("search_context"),
            "arguments": .object(["query": .string("findmeplease"), "limit": .integer(99)]),
        ]),
    ])
    let badResult = try #require(bad["result"]?.objectValue)
    #expect(badResult["isError"] == .bool(true))
    let badText = try #require(badResult["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    #expect(badText.contains("`limit`"), "got: \(badText)")
}

// MARK: - Random equivalence with a reference matcher

private let searchTokens = [
    "milk", "Milk", "MILK", "café", "cafe", "CAFÉ", "naïve", "résumé", "groceries",
    "日本語テスト", "中文词彙", "東京", "北京", "hello", "world", "hello-world",
    "don't", "a", "ab", "to", "x1", "123", "AND", "NEAR", "straße", "STRASSE",
    "æther", "Æther", "sourdough", "weekend", "shop", "rota", "zebra",
    String(repeating: "verylongword", count: 12),
]

private func randomNote(rng: inout SeededRandom) -> String {
    func sentence(_ count: Int) -> String {
        (0..<count).map { _ in searchTokens[Int(rng.next() % UInt64(searchTokens.count))] }
            .joined(separator: " ")
    }
    var lines = ["# \(sentence(2))", ""]
    lines.append(sentence(8) + ".")
    if rng.next() % 2 == 0 {
        lines += ["", "## \(sentence(2))", "", sentence(10) + "."]
    }
    lines.append(sentence(6) + ".")
    return lines.joined(separator: "\n") + "\n"
}

private func randomQuery(rng: inout SeededRandom) -> String {
    func token() -> String { searchTokens[Int(rng.next() % UInt64(searchTokens.count))] }
    switch rng.next() % 10 {
    case 0:
        return "\"\(token()) \(token())\""
    case 1:
        return "\(token()) \(token()) \(["*", "-", ";", "AND", "NEAR", "\""].randomElement(using: &rng) ?? "*")"
    case 2:
        return "\(token())*"
    default:
        let count = 1 + Int(rng.next() % 3)
        return (0..<count).map { _ in token() }.joined(separator: " ")
    }
}

@Test func randomVaultsAgreeWithReferenceOnBothPaths() async throws {
    // 250 vaults x 8 queries = 2,000 cases. Seed printed for reproduction.
    let vaultCount = 250, queriesPerVault = 8
    print("search equivalence seed=\(searchSeed) vaults=\(vaultCount) queries=\(vaultCount * queriesPerVault)")
    var rng = SeededRandom(seed: searchSeed)
    let folders = ["Scratch", "Projects/Alpha", "Projects/Beta", "Notes"]
    for vaultIndex in 0..<vaultCount {
        let vault = try SearchVault()
        defer { vault.cleanup() }
        var files: [(path: String, text: String)] = []
        let noteCount = 4 + Int(rng.next() % 6)
        for noteIndex in 0..<noteCount {
            let folder = folders[Int(rng.next() % UInt64(folders.count))]
            let stem = searchTokens[Int(rng.next() % UInt64(searchTokens.count))]
                .replacingOccurrences(of: "/", with: "-")
            let path = "\(folder)/n\(noteIndex)-\(stem).md"
            let text = randomNote(rng: &rng)
            try vault.write(path, text)
            files.append((path, text))
        }
        try await vault.buildIndex()
        for queryIndex in 0..<queriesPerVault {
            let query = randomQuery(rng: &rng)
            let expected = Set(files.filter { file in
                let stem = ((file.path as NSString).lastPathComponent as NSString).deletingPathExtension
                return ReferenceMatcher.matches(
                    query: query, title: ReferenceMatcher.title(of: file.text),
                    stem: stem, text: file.text)
            }.map(\.path))
            for indexed in [true, false] {
                let reply = try await vault.search(query, indexed: indexed)
                let got = try vault.paths(reply)
                #expect(got == expected,
                        "seed=\(searchSeed) vault=\(vaultIndex) query=\(queryIndex) indexed=\(indexed) query=\(query.debugDescription) expected=\(expected) got=\(got)")
            }
        }
    }
}

// MARK: - Random privacy: private notes leave no trace

@Test func randomPrivateNotesLeaveNoTrace() async throws {
    // 1,000 vaults, one query each, both paths, before/after removal.
    let vaultCount = 1_000
    print("search privacy seed=\(searchSeed) vaults=\(vaultCount)")
    var rng = SeededRandom(seed: searchSeed ^ 0x5EED)
    for vaultIndex in 0..<vaultCount {
        let vault = try SearchVault()
        defer { vault.cleanup() }
        var removable: [String] = []   // files deleted for the stripped vault
        let publicCount = 1 + Int(rng.next() % 3)
        for i in 0..<publicCount {
            try vault.write("Scratch/pub\(i).md", "# Public \(i)\n\nzebratoken and sharedwords here.\n")
        }
        switch rng.next() % 5 {
        case 0:
            try vault.write("Scratch/priv.md", "# Secret\n\nzebratoken #private\n")
            removable = ["Scratch/priv.md"]
        case 1:
            try vault.write("Scratch/priv.md", "---\nprivate: true\n---\n# Secret\n\nzebratoken and sharedwords.\n")
            removable = ["Scratch/priv.md"]
        case 2:
            try vault.write("Scratch/priv.md", "---\ntags: [private]\n---\n# Secret\n\nzebratoken and sharedwords.\n")
            removable = ["Scratch/priv.md"]
        case 3:
            // Its companion is private, so the pair is private material.
            try vault.write("Scratch/priv.md", "# Secret\n\nzebratoken and sharedwords.\n")
            try vault.write("Scratch/priv.md.md", "# Marks\n\nThis companion is #private.\n")
            removable = ["Scratch/priv.md", "Scratch/priv.md.md"]
        default:
            try vault.write("Clipboard/priv.md", "# Clip\n\nzebratoken and sharedwords.\n")
            try vault.write(".trash/priv.md", "# Trash\n\nzebratoken and sharedwords.\n")
            removable = ["Clipboard/priv.md", ".trash/priv.md"]
        }
        try await vault.buildIndex()
        let query = rng.next() % 2 == 0 ? "zebratoken" : "sharedwords"

        var before: [Bool: CheckedReply] = [:]
        for indexed in [true, false] {
            before[indexed] = try await vault.search(query, indexed: indexed)
        }
        for path in removable { try? FileManager.default.removeItem(at: vault.url(path)) }
        for indexed in [true, false] {
            let stripped = try await vault.search(query, indexed: indexed)
            let original = try #require(before[indexed])
            #expect(stripped.plainText == original.plainText,
                    "seed=\(searchSeed) vault=\(vaultIndex) indexed=\(indexed) query=\(query)\nfull:\n\(original.plainText)\nstripped:\n\(stripped.plainText)")
            #expect(stripped.structuredContent == original.structuredContent,
                    "seed=\(searchSeed) vault=\(vaultIndex) indexed=\(indexed)")
        }
    }
}

// MARK: - 10,000 notes (opt-in; run in a release build)

@Test func tenThousandNotesTimes() async throws {
    guard ProcessInfo.processInfo.environment["CONTEXT_SEARCH_BENCH"] != nil else { return }
    let vault = try SearchVault()
    defer { vault.cleanup() }
    let filler = (0..<300).map { "word\($0 % 40)" }.joined(separator: " ")
    for i in 0..<10_000 {
        let body = i % 100 == 0 ? "\(filler) needleword" : filler
        try vault.write("Scratch/n\(i).md", "# Note \(i)\n\n\(body)\n")
    }
    let indexStart = ContinuousClock.now
    try await vault.buildIndex()
    let indexBuilt = ContinuousClock.now - indexStart

    // The tool itself caps work at 2 seconds; the bench measures the
    // search engine with a long deadline (waits at least 60 s allowed).
    let deadline = ContinuousClock.now.advanced(by: .seconds(600))
    let indexedStart = ContinuousClock.now
    let indexed = try await ToolSearch.search(
        query: "needleword", vaultRoot: vault.root, databaseURL: vault.indexURL,
        registry: .standard, deadline: deadline)
    let indexedTime = ContinuousClock.now - indexedStart
    let directStart = ContinuousClock.now
    let direct = try await ToolSearch.search(
        query: "needleword", vaultRoot: vault.root, databaseURL: vault.missingIndexURL,
        registry: .standard, deadline: deadline)
    let directTime = ContinuousClock.now - directStart
    // And what the tool, with its 2-second cap, makes of the same vault.
    let toolIndexed = try await vault.search("needleword", indexed: true)
    print("10k notes: index build \(indexBuilt), indexed search \(indexedTime) (\(indexed.hits.count) hits, truncated \(indexed.truncated)), "
        + "direct search \(directTime) (\(direct.hits.count) hits, truncated \(direct.truncated)), "
        + "tool-path indexed hits \(try resultObjects(toolIndexed).count)")
    #expect(indexed.hits.count == 100)
    // The direct path reads at most 2,000 files (in path order), so only
    // the needle notes among those are found, and it says so.
    #expect(direct.hits.count > 0)
    #expect(direct.truncated)
    #expect(!indexed.truncated)
}
