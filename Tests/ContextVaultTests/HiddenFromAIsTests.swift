@testable import ContextVault
import Foundation
import Testing

/// The person's list "No AI ever sees": tags and folders.
@Suite struct HiddenFromAIsTests {
    private func tags(_ names: String...) -> HiddenFromAIs { HiddenFromAIs(tagsOf: names.map { .tag($0) }) }

    private static func hasBareKeyLine(_ text: String) -> Bool {
        let padding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}"))
        return text.split(whereSeparator: \.isNewline).contains {
            let line = $0.lowercased().trimmingCharacters(in: padding)
            guard !line.hasPrefix("-") else { return false }
            let quotes = "\"'“”‘’*"
            let key = line.drop { $0.isWhitespace || "-?".contains($0) || quotes.contains($0) }
            return key.hasPrefix("private") && key.dropFirst(7).allSatisfy { $0.isWhitespace || quotes.contains($0) }
        }
    }

    @Test func zeroWidthPaddingAroundADamagedPrivateKey() {
        let text = "---\n\u{200B}\"- Private\n\u{200B}"
        #expect(NotePrivacy.isPrivate(text: text))
        #expect(Self.hasBareKeyLine(text))
        #expect(!tags("работа").hides(text: text.replacingOccurrences(of: "Private", with: "Работа")))
        #expect(!Self.hasBareKeyLine("---\n- Private\n---"))
    }

    // MARK: - Tags

    /// Whatever stands round it: where `#private` counts, so does `#client`,
    /// and where `#private` doesn't, neither does the other.
    @Test func aTagCountsWherePrivateDoes() {
        let pieces = [
            "#private", "#Private", "#PRIVATE/acme", "#private/", "#privateer", "#private-x", "#private_", "#private.", "tags: private", "- Private", "title: private", "x#private", "&#private",
            "https://a.b/c#private", "[a](b#private)", "[[Note#private]]", "`#private`", "```\n", "---\n", "tags: ", "tags:\n  - ", "tag: [work, ", "]", "\"", "'",
            "\"#private\"", "# ", "\n", "\n\n", " ", "é", "\u{200B}", "\r\n", "\t", "title: ", ",", "(", ")", "word", "#", "##private", "\\#private",
        ]
        var rng = SystemRandomNumberGenerator(), hiddenOnes = 0
        for name in ["client", "q", "x-ray_2", "работа", "caf\u{E9}", "会議"] {
            let hidden = tags(name)
            for _ in 0..<1_500 {
                let text = (0..<Int.random(in: 1...9, using: &rng)).map { _ in pieces.randomElement(using: &rng) ?? "" }.joined()
                let other = text.replacingOccurrences(of: "Private", with: name.capitalized).replacingOccurrences(of: "PRIVATE", with: name.uppercased())
                    .replacingOccurrences(of: "private", with: name)
                let expected = NotePrivacy.isPrivate(text: text)
                if expected { hiddenOnes += 1 }
                // One exception, on purpose: in a damaged header a line that is only
                // `private` counts as the key `private` with its colon missing, and
                // that key is `#private`'s alone (see `NotePrivacy`). It turned up
                // at random, as `"\t---\n\"- Private"`.
                #expect(hidden.hides(text: other) == expected || (expected && Self.hasBareKeyLine(text)), "\(name): \(text.debugDescription)")
                #expect(HiddenFromAIs.onlyPrivate.hides(text: other) == false, "\(other.debugDescription)")
                #expect(hidden.hides(text: text) || !expected)
            }
        }
        #expect(hiddenOnes > 1_000)
    }

    @Test(arguments: [
        ("client", "#client", true), ("client", "#CLIENT now", true), ("client", "#client/acme/x", true), ("client", "#clients", false), ("client", "#client-x", false),
        ("client", "#client2", false), ("client", "client", false), ("client", "---\ntags: [a, Client/b]\n---\n", true), ("client", "---\ntags: clients\n---\n", false),
        ("client", "---\nclient: true\n---\n", false), ("client", "#clie\u{301}nt", false), ("client", "#client\u{301}", false),
        ("caf\u{E9}", "#cafe\u{301}", true), ("cafe\u{301}", "#CAF\u{C9}/bar", true), ("caf\u{E9}", "#cafe", false), ("cafe", "#caf\u{E9}", false),
        ("caf\u{E9}", "---\ntags:\n  - cafe\u{301}\n---\n", true), ("caf\u{E9}", "#caf\u{E9}s", false),
        ("stra\u{DF}e", "#STRASSE", true), ("работа", "#РАБОТА/личное", true), ("работа", "#работать", false),
        ("client/acme", "#client/acme", true), ("client/acme", "#client/acme/x", true), ("client/acme", "#client", false), ("client/acme", "#client/acmes", false),
        ("a", "#a", true), ("a", "#ab", false), ("2027", "#2027", true),
        ("🔒", "a #🔒 b", true), ("🔒", "---\ntags: [a, 🔒]\n---\n", true), ("🔒", "🔒 and #lock", false), ("⚠️", "#\u{26A0}", true),
    ])
    func oneTag(name: String, text: String, expected: Bool) {
        #expect(tags(name).hides(text: text) == expected)
        guard !text.hasPrefix("---") else { return }
        for pad in 0..<20 { #expect(tags("zzz", name).hides(text: String(repeating: "\n", count: pad) + "word " + text) == expected) }
    }

    /// Longer than the step the search takes.
    @Test func aVeryLongTagIsFound() {
        let name = String(repeating: "abcdefghij", count: 20)
        for pad in 0..<130 { #expect(tags(name).hides(text: String(repeating: " ", count: pad) + "#" + name.uppercased() + " x")) }
        #expect(!tags(name).hides(text: "#" + name + "k") && !tags(name).hides(text: "#" + name.dropLast()))
    }

    @Test func privateNeverDependsOnTheList() {
        for hidden in [HiddenFromAIs.onlyPrivate, tags("client"), tags("private"), tags("private/x")] {
            for text in ["#private", "#Private/x", "---\nprivate: yes\n---\n", "---\ntags: private\n---\n"] { #expect(hidden.hides(text: text)) }
            #expect(hidden.hides(data: Data([0xFF, 0xFE, 0x61, 0])) && hidden.hides(data: Data("a\0".utf8)))
            #expect(!hidden.hides(text: "plain"))
        }
        #expect(tags("private") == .onlyPrivate)
    }

    // MARK: - One line of the list

    @Test(arguments: [
        ("#client", "#client"), (" #client ", "#client"), ("#client/", "#client"), ("#client/*", "#client"), ("#client/…", "#client"), ("#Client/Acme", "#Client/Acme"),
        ("Clients/", "Clients/"), ("./Clients//Acme/", "Clients/Acme/"), ("./#odd/", "./#odd/"), ("./", "./"),
        ("client", nil), ("Clients/Acme", nil), ("", nil), ("#", nil), ("# client", nil), ("#a b", nil), ("#a#b", nil), ("/", nil), ("/Users/x/", nil), ("../x/", nil), ("a/../../b/", nil),
    ] as [(String, String?)])
    func aLineIsATagOrAFolder(line: String, stored: String?) {
        #expect(HiddenFromAIs.Entry(line)?.stored == stored)
        if let stored { #expect(HiddenFromAIs.Entry(stored)?.stored == stored) }
    }

    // MARK: - Folders

    private final class Place {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-\(UUID().uuidString)")
        var root: URL { temp.appendingPathComponent("vault") }
        var settings: URL { temp.appendingPathComponent("settings.json") }
        let list: HiddenList
        var vault: BaseVault { BaseVault(root: root, hiddenList: list) }

        init() throws {
            // Made-up settings: one line of the file is one line of the list.
            list = HiddenList(settingsURL: temp.appendingPathComponent("settings.json")) { data in
                guard let text = String(data: data, encoding: .utf8), !text.contains("damaged") else { throw CocoaError(.fileReadCorruptFile) }
                return text.components(separatedBy: "\n")
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: temp) }

        func put(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            return url
        }

        func hide(_ lines: String...) throws { try Data(lines.joined(separator: "\n").utf8).write(to: settings, options: .atomic) }
        func hides(_ path: String) throws -> Bool { try vault.hiddenFromAIs().hides(at: root.appendingPathComponent(path)) }
    }

    @Test func aFolderHidesAllThatIsReallyInIt() throws {
        let place = try Place()
        for path in ["Clients/a.md", "Clients/2027/b.md", "Clients2/c.md", "Other/d.md", "Gr\u{F6}\u{DF}e/e.md"] { _ = try place.put(path) }
        try FileManager.default.createSymbolicLink(at: place.root.appendingPathComponent("Other/in.md"), withDestinationURL: place.root.appendingPathComponent("Clients/a.md"))
        try FileManager.default.createSymbolicLink(at: place.root.appendingPathComponent("Other/way"), withDestinationURL: place.root.appendingPathComponent("Clients"))
        try FileManager.default.createSymbolicLink(at: place.root.appendingPathComponent("Clients/out"), withDestinationURL: place.root.appendingPathComponent("Other"))
        let sameCase = !FileManager.default.fileExists(atPath: place.root.appendingPathComponent("CLIENTS").path)
        for line in ["Clients/", "./Clients/"] + (sameCase ? [] : ["clients/", "CLIENTS/"]) {
            try place.hide(line)
            for path in ["Clients/a.md", "Clients", "Clients/2027/b.md", "Other/../Clients/a.md", "Clients/2027/../a.md", "Other/in.md", "Other/way/2027/b.md",
                         // Asked for by a way through it.
                         "Clients/out/d.md", "Clients/../Clients/a.md"] + (sameCase ? [] : ["cLIENTS/A.md"]) {
                #expect(try place.hides(path), "\(line) \(path)")
            }
            for path in ["Clients2/c.md", "Other/d.md", "Other", ""] { #expect(try !place.hides(path), "\(line) \(path)") }
        }
        try place.hide("Gro\u{308}\u{DF}e/")
        #expect(try place.hides("Gr\u{F6}\u{DF}e/e.md") && place.hides("Gro\u{308}\u{DF}e/e.md") && !place.hides("Clients/a.md"))
        // Another name on the disk for the vault itself.
        try place.hide("Clients/")
        let link = place.temp.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.root)
        let linked = BaseVault(root: link, hiddenList: place.list)
        #expect(try linked.hiddenFromAIs().hides(at: link.appendingPathComponent("Clients/a.md")))
        #expect(try place.vault.hiddenFromAIs().hides(at: link.appendingPathComponent("Clients/a.md")))
        #expect(try !linked.hiddenFromAIs().hides(at: link.appendingPathComponent("Other/d.md")))
        try place.hide("./")
        #expect(try place.hides("Other/d.md"))
        // What isn't there can't be judged.
        try place.hide("Clients/")
        #expect(try place.hides("Nowhere/x.md"))
    }

    @Test func aMoveCountsAtOnce() throws {
        let place = try Place()
        let inside = try place.put("Clients/a.md"), outside = try place.put("Other/b.md")
        try place.hide("Clients/")
        let hidden = try place.vault.hiddenFromAIs()
        try FileManager.default.moveItem(at: inside, to: place.root.appendingPathComponent("Other/a.md"))
        try FileManager.default.moveItem(at: outside, to: place.root.appendingPathComponent("Clients/b.md"))
        #expect(!hidden.hides(at: place.root.appendingPathComponent("Other/a.md")) && hidden.hides(at: place.root.appendingPathComponent("Clients/b.md")))
    }

    /// Nobody can tell where its notes went, so nothing may go out until the
    /// person looks. Never "one hidden folder less".
    @Test func aRenamedFolderStopsEverything() throws {
        let place = try Place()
        _ = try place.put("Clients/a.md")
        try place.hide("#x", "Clients/")
        #expect(try place.hides("Clients/a.md"))
        try FileManager.default.moveItem(at: place.root.appendingPathComponent("Clients"), to: place.root.appendingPathComponent("Customers"))
        #expect(throws: HiddenListError.folderMissing("Clients")) { try place.vault.hiddenFromAIs() }
        #expect(!CompanionRule(vault: place.vault).noneIsPrivate(for: place.root.appendingPathComponent("Customers/a.md")))
        // A file of that name is no folder.
        _ = try place.put("Clients")
        #expect(throws: HiddenListError.folderMissing("Clients")) { try place.vault.hiddenFromAIs() }
        try place.hide("#x", "Customers/")
        #expect(try place.hides("Customers/a.md"))
    }

    @Test func aChosenFolderIsOneInTheVault() throws {
        let place = try Place()
        for path in ["Clients/2027/a.md", ".trash/b.md", "#odd/c.md"] { _ = try place.put(path) }
        let outside = place.temp.appendingPathComponent("vault2")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: place.root.appendingPathComponent("away"), withDestinationURL: outside)
        func entry(_ url: URL) -> String? { HiddenFromAIs.Entry(folder: url, in: place.vault)?.stored }
        #expect(entry(place.root.appendingPathComponent("Clients")) == "Clients/")
        #expect(entry(place.root.appendingPathComponent("Clients/2027/../2027/")) == "Clients/2027/")
        #expect(entry(place.root.appendingPathComponent("#odd")) == "./#odd/")
        // A link is the folder it leads to.
        try FileManager.default.createSymbolicLink(at: place.root.appendingPathComponent("near"), withDestinationURL: place.root.appendingPathComponent("Clients"))
        #expect(entry(place.root.appendingPathComponent("near")) == "Clients/")
        for url in [place.root, outside, place.temp, URL(fileURLWithPath: "/"), place.root.appendingPathComponent(".trash"), place.root.appendingPathComponent("away"),
                    place.root.appendingPathComponent("Clients/2027/a.md"), place.root.appendingPathComponent("None")] {
            #expect(entry(url) == nil, "\(url.lastPathComponent)")
        }
    }

    // MARK: - The list in the settings

    @Test func theListIsReadForEveryQuestion() throws {
        let place = try Place(), vault = place.vault
        #expect(try vault.hiddenFromAIs() == .onlyPrivate, "no file: nobody chose anything")
        try place.hide("#client")
        #expect(try vault.hiddenFromAIs().hides(text: "#client"))
        try place.hide("#other")
        #expect(try !vault.hiddenFromAIs().hides(text: "#client") && vault.hiddenFromAIs().hides(text: "#other"))
        for damaged in ["damaged", "#client\nclient", "#client\n/Users/"] {
            try place.hide(damaged)
            #expect(throws: HiddenListError.unreadable) { try vault.hiddenFromAIs() }
            // A merge can't wait: it goes by what was known last.
            #expect(vault.hiddenList.tags().hides(text: "#other"))
        }
        try FileManager.default.removeItem(at: place.settings)
        try FileManager.default.createDirectory(at: place.settings, withIntermediateDirectories: true)
        #expect(throws: HiddenListError.unreadable) { try vault.hiddenFromAIs() }
        try FileManager.default.removeItem(at: place.settings)
        // A link to a file that is gone is there, and says nothing.
        try FileManager.default.createSymbolicLink(at: place.settings, withDestinationURL: place.temp.appendingPathComponent("gone"))
        #expect(throws: HiddenListError.unreadable) { try vault.hiddenFromAIs() }
    }

    /// A companion that carries such a tag, or lies in such a folder, hides
    /// its file. Damaged settings hide every file.
    @Test func aCompanionWithSuchATagHidesItsFile() throws {
        let place = try Place()
        let file = try place.put("Files/plan.txt"), other = try place.put("Files/open.txt")
        try Data("Mine. #client\n".utf8).write(to: place.root.appendingPathComponent("Files/plan.txt.md"))
        let rule = CompanionRule(vault: place.vault)
        #expect(rule.verdict(for: file, bytes: Data("x".utf8)) == .whole)
        try place.hide("#client")
        #expect(rule.verdict(for: file, bytes: Data("x".utf8)) == .hidden && !rule.noneIsPrivate(for: file) && !rule.isKnownPublic(file))
        #expect(rule.verdict(for: other, bytes: Data("x".utf8)) == .whole && rule.isKnownPublic(other))
        try place.hide("damaged")
        #expect(rule.verdict(for: other, bytes: Data("x".utf8)) == .hidden && !rule.isKnownPublic(other))
    }
}
