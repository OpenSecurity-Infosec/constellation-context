import ContextDomain
@testable import ContextIndex
import ContextVault
import Foundation
import Testing
@testable import ContextAutomation

/// Random vaults, with every way there is to keep something from an AI.
@Suite struct SearchContextPrivacyTests {
    /// Deletes what private notes there are and gives their places back.
    private struct Made {
        let vault: SearchVault
        var hidden: [String] = []
        /// Words that must never come out.
        var held: [String] = []
        var password = ""
    }

    private static let words = ["zebra", "apple", "pear", "café", "東京", "会議", "milk"]
    private static let folders = ["A", "Scratch", "Projects/Mill/docs", "Linked", "Z"]

    private func write(_ vault: SearchVault, _ path: String, _ text: String, _ rng: inout SeededRandom) throws {
        // Few dates, so that many tie.
        try vault.write(path, text, modified: Date(timeIntervalSince1970: 1_700_000_000 + Double(rng.next() % 4) * 86_400))
    }

    private func mark(_ vault: SearchVault, _ path: String, _ ids: [String], linked: Bool) throws {
        let file = vault.url(path)
        try CompanionStore(base: BaseVault(root: vault.root), linkedFolders: linked ? [file.deletingLastPathComponent()] : [])
            .save(.leaveOut(ids, fileHash: try DocumentFile(reading: file).hash), for: file, basedOn: nil)
    }

    /// Where a companion for `path` is when its folder is a linked vault.
    private func linkedPlace(_ vault: SearchVault, _ path: String) throws -> String {
        let file = vault.url(path)
        let place = try CompanionStore(base: BaseVault(root: vault.root), linkedFolders: [file.deletingLastPathComponent()]).location(for: file)
        return "Companions/" + place.deletingLastPathComponent().lastPathComponent + "/" + place.lastPathComponent
    }

    private func add(_ count: Int, from start: Int, to made: inout Made, _ rng: inout SeededRandom) throws {
        let vault = made.vault
        for n in start..<start + count {
            func word() -> String { Self.words[Int(rng.next() % UInt64(Self.words.count))] }
            func some(_ most: Int) -> String { (0...Int(rng.next() % UInt64(most))).map { _ in word() }.joined(separator: " ") }
            let folder = Self.folders[Int(rng.next() % UInt64(Self.folders.count))]
            let linked = rng.next() % 2 == 0
            let path = "\(folder)/\(rng.next() % 3 == 0 ? word() + " " : "")n\(n).md"
            let body = "# \(some(2))\n\n\(some(12)) \(some(30))\n\n\(some(20))"
            let held = "held\(n)word"
            switch rng.next() % 12 {
            case 0: // Private, and the first in every order.
                try write(vault, path, body + "\n#private \(held)\n", &rng)
                made.hidden.append(path); made.held.append(held)
            case 1:
                try write(vault, path, "---\nprivate: true\n---\n" + body + " \(held)\n", &rng)
                made.hidden.append(path); made.held.append(held)
            case 2: // Its companion is private, in either place.
                try write(vault, path, body + " \(held)\n", &rng)
                let companion = linked ? try linkedPlace(vault, path) : path + ".md"
                try write(vault, companion, "Mine alone. #private \(some(3))\n", &rng)
                made.hidden += [path, companion]; made.held.append(held)
            case 3, 4: // Parts left out, marked in either place.
                let text = path.replacing(".md", with: ".txt")
                try write(vault, text, "\(some(4))\n\n\(word()) \(held) \(some(6))\n\n\(some(9))\n", &rng)
                try mark(vault, text, ["t1#2"], linked: linked)
                made.held.append(held)
            case 5: // The title left out.
                try write(vault, path, "# \(word()) \(held)\n\n\(some(9))\n", &rng)
                try mark(vault, path, ["t1#1"], linked: linked)
                made.held.append(held)
            case 6: // Marked under a name that is gone, so nobody may see it.
                try write(vault, "\(folder)/old\(n).txt", "\(some(5)) \(held)\n\nmore \(n)\n", &rng)
                try mark(vault, "\(folder)/old\(n).txt", ["t1#1"], linked: linked)
                try FileManager.default.moveItem(at: vault.url("\(folder)/old\(n).txt"), to: vault.url("\(folder)/new\(n).txt"))
                made.held.append(held)
            case 7: // Not text, not a note, or not to be read.
                try FileManager.default.createDirectory(at: vault.url(folder), withIntermediateDirectories: true)
                try Data([0x63, 0xE9, 0x20] + Array(some(3).utf8)).write(to: vault.url("\(folder)/latin\(n).md"))
                made.hidden.append("\(folder)/latin\(n).md")
            case 8:
                try write(vault, path, "\(body)\npassword: \(made.password)\n\(some(20))\n", &rng)
            default:
                try write(vault, path, body + "\n", &rng)
            }
        }
    }

    private func made(_ rng: inout SeededRandom) async throws -> Made {
        var made = Made(vault: try SearchVault())
        made.password = "Tr0ub\(rng.next() % 10_000)dor&3xK9"
        try add(10 + Int(rng.next() % 25), from: 0, to: &made, &rng)
        try await made.vault.buildIndex()
        // The index knows nothing of these.
        try add(Int(rng.next() % 12), from: 100, to: &made, &rng)
        return made
    }

    private func query(_ rng: inout SeededRandom) -> String {
        let one = Self.words[Int(rng.next() % UInt64(Self.words.count))], other = Self.words[Int(rng.next() % UInt64(Self.words.count))]
        return [one, one, one + " " + other, "\"\(one) \(other)\"", "n1"][Int(rng.next() % 5)]
    }

    /// Byte for byte the same answer with the private notes and without, on
    /// both paths, with limits small enough to be reached.
    @Test func privateNotesLeaveNoTraceAtTheLimits() async throws {
        try await runPrivacyDifferential(vaults: 15)
    }

    /// The long run: 150 vaults. Opt in with CONTEXT_SEARCH_PRIVACY_LONG=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_SEARCH_PRIVACY_LONG"] != nil))
    func privateNotesLeaveNoTraceAtTheLimitsLong() async throws {
        try await runPrivacyDifferential(vaults: 150)
    }

    private func runPrivacyDifferential(vaults: Int) async throws {
        var rng = SeededRandom(seed: searchSeed ^ 0x5EED)
        var full = 0, more = 0, total = 0
        for number in 0..<vaults {
            let made = try await made(&rng), vault = made.vault
            defer { vault.cleanup() }
            let asked = (0..<4).map { _ in (query(&rng), 1 + Int(rng.next() % 6), 600 + Int(rng.next() % 3_000)) }
            func answers() async throws -> [Data] {
                var all: [Data] = []
                // One Automation per phase and byte limit, reused for its queries.
                var apis: [String: Automation] = [:]
                for (query, limit, bytes) in asked {
                    for index in [vault.indexURL, vault.missingIndexURL] {
                        let key = "\(index.path)-\(bytes)"
                        let api = apis[key] ?? Automation(vault: BaseVault(root: vault.root), tools: .patient(bytes: bytes), indexURL: index)
                        apis[key] = api
                        let reply = try await api.call("search_context", arguments: ["query": .string(query), "limit": .integer(Int64(limit))])
                        let sent = try #require(MCP.encode(MCP.toolResult(id: .integer(1), reply)))
                        #expect(sent.count <= max(bytes, 700), "vault \(number)")
                        total += 1
                        if try resultObjects(reply).count == limit { full += 1 }
                        if reply.structuredContent?.objectValue?["more"] == .bool(true) { more += 1 }
                        all.append(sent)
                    }
                }
                return all
            }
            let with = try await answers()
            for path in made.hidden { try FileManager.default.removeItem(at: vault.url(path)) }
            let stale = try await answers()
            try await vault.buildIndex()
            let without = try await answers()
            for i in with.indices {
                let what = "vault \(number), \(asked[i / 2]), \(i % 2 == 0 ? "index" : "files")"
                #expect(with[i] == without[i], "\(what)\n\(String(decoding: with[i], as: UTF8.self))\n\(String(decoding: without[i], as: UTF8.self))")
                #expect(with[i] == stale[i], "\(what), old index")
                #expect(with[i] == with[i / 2 * 2], "\(what): the two paths differ")
            }
        }
        #expect(full > total / 4 && more > total / 4, "the limits were reached: \(full) and \(more) of \(total)")
    }

    /// What search finds can be opened, and it says nothing the other tools
    /// would hold back.
    @Test func whatIsFoundCanBeOpened() async throws {
        var rng = SeededRandom(seed: searchSeed ^ 0x0BEE)
        var opened = 0
        for number in 0..<100 {
            let made = try await made(&rng), vault = made.vault
            defer { vault.cleanup() }
            for indexed in [true, false] {
                let api = vault.automation(indexed: indexed)
                for query in [query(&rng), query(&rng)] {
                    let reply = try await vault.search(query, indexed: indexed, api: api)
                    let sent = String(describing: reply.jsonValue)
                    for word in made.held + [made.password] { #expect(!sent.contains(word), "vault \(number) \(query)") }
                    for hit in try resultObjects(reply) {
                        let path = try #require(hit["path"]?.stringValue)
                        let file = try await api.call("read_file", arguments: ["path": .string(path)])
                        #expect(!file.isError, "vault \(number): \(path)")
                        // The file, as that tool shows it, has the passage in it.
                        func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
                        let passage = try #require(hit["snippet"]?.stringValue).trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                        #expect(plain(file.plainText).contains(passage), "vault \(number): \(path)\n\(passage)\n\(file.plainText)")
                        opened += 1
                    }
                }
                // Asking for it by name gives nothing away either.
                for word in made.held.prefix(6) {
                    let reply = try await vault.search(word, indexed: indexed, api: api)
                    #expect(try resultObjects(reply).isEmpty, "vault \(number) \(word)")
                }
                #expect(try resultObjects(try await vault.search("Tr0ub", indexed: indexed, api: api)).isEmpty, "a password can't be guessed by its start")
            }
        }
        #expect(opened > 500)
    }

    /// A renamed file without an extension, whose companion can't be read:
    /// neither tool may show what the marks hold back, leave-out or private.
    @Test func renamedExtensionlessWithUnreadableCompanionStaysClosed() async throws {
        func closed(_ vault: SearchVault, _ renamed: String, held: String) async throws {
            let api = vault.automation(indexed: false)
            let reply = try await vault.search("zebra", indexed: false, api: api)
            #expect(!(try vault.paths(reply)).contains(renamed))
            #expect(!reply.plainText.contains(held))
            var readText = ""
            if let file = try? await api.call("read_file", arguments: ["path": .string(renamed)]) {
                readText = file.plainText
            }
            #expect(!readText.contains(held))
        }
        func unreadable(_ path: String) throws {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        }
        func readable(_ path: String) { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }

        do { // Leave-out marks in the companion that is now away and unreadable.
            let vault = try SearchVault(); defer { vault.cleanup() }
            try vault.write("N/Notes", "first zebra words here\n\nzebra heldleaveout hidden words\n\nthird zebra tail\n")
            try mark(vault, "N/Notes", ["t1#2"], linked: false)
            try FileManager.default.moveItem(at: vault.url("N/Notes"), to: vault.url("N/Renamed"))
            defer { readable(vault.url("N/Notes.md").path) }
            try unreadable(vault.url("N/Notes.md").path)
            try await closed(vault, "N/Renamed", held: "heldleaveout")
        }
        do { // A private companion, likewise away and unreadable.
            let vault = try SearchVault(); defer { vault.cleanup() }
            try vault.write("N/PrivNotes", "zebra heldprivword here\n")
            let file = vault.url("N/PrivNotes")
            try CompanionStore(base: BaseVault(root: vault.root), linkedFolders: [])
                .save(.note("Mine alone. #private\n", fileHash: try DocumentFile(reading: file).hash), for: file, basedOn: nil)
            try FileManager.default.moveItem(at: file, to: vault.url("N/RenamedPriv"))
            defer { readable(vault.url("N/PrivNotes.md").path) }
            try unreadable(vault.url("N/PrivNotes.md").path)
            try await closed(vault, "N/RenamedPriv", held: "heldprivword")
        }
    }
}
