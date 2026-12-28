import ContextDomain
import Foundation
import Testing

@Suite struct PackManifestTests {
    static let sample = """
        ---
        title: Larkspur
        type: pack
        client_data: true
        allowed_ais: ["claude-code", "servitor"]
        owner: made up
        items:
          - {"note": "Projects/Larkspur/findings.md"}
          - {"file": "Projects/Larkspur/docs/sow.pdf", "pages": [3, 4], "words_only": true}
          - {"board": "Boards/network.excalidraw", "region": {"x": 0.1, "y": 0.2, "width": 0.5, "height": 0.4}}
          - {"tag": "#vpn", "limit": 7}
          - {"table": "Files/hosts.sqlite", "query": "which hosts run 9.1.4?"}
        aliases: [one, two]
        ---
        # Larkspur

        Body with [[a link]] and ![[an embed]].

        """

    @Test func readsEveryKindOfItem() throws {
        let manifest = try #require(PackManifest(parsing: Self.sample))
        #expect(manifest.clientData)
        #expect(manifest.allowedAIs == ["claude-code", "servitor"])
        #expect(manifest.items == [
            .note(path: "Projects/Larkspur/findings.md"),
            .file(path: "Projects/Larkspur/docs/sow.pdf", pages: [3, 4], wordsOnly: true),
            .board(path: "Boards/network.excalidraw", region: .init(x: 0.1, y: 0.2, width: 0.5, height: 0.4)),
            .tag("#vpn", limit: 7),
            .table(path: "Files/hosts.sqlite", query: "which hosts run 9.1.4?"),
        ])
        #expect(manifest.items[1].detail == "pages 3 and 4, words only")
        #expect(manifest.items[3].detail == "Everything tagged #vpn")
    }

    @Test func writingWithoutChangesKeepsEveryByte() throws {
        let manifest = try #require(PackManifest(parsing: Self.sample))
        let again = manifest.writing(into: Self.sample)
        // Only the pack keys are written again, in the place of the first one.
        let parsed = try #require(PackManifest(parsing: again))
        #expect(parsed == manifest)
        #expect(again.contains("owner: made up\n"))
        #expect(again.contains("aliases: [one, two]\n"))
        #expect(again.contains("title: Larkspur\n"))
        #expect(again.hasSuffix("# Larkspur\n\nBody with [[a link]] and ![[an embed]].\n"))
        // A second round changes nothing.
        #expect(manifest.writing(into: again) == again)
    }

    @Test func changingTheListLeavesTheRestAlone() throws {
        var manifest = try #require(PackManifest(parsing: Self.sample))
        manifest.items.append(.note(path: "Projects/Larkspur/extra.md"))
        manifest.allowedAIs = ["servitor"]
        let text = manifest.writing(into: Self.sample)
        let parsed = try #require(PackManifest(parsing: text))
        #expect(parsed == manifest)
        let before = Self.sample.components(separatedBy: "\n").filter { !$0.hasPrefix("  - ") }
        for line in ["title: Larkspur", "owner: made up", "aliases: [one, two]", "# Larkspur", "Body with [[a link]] and ![[an embed]]."] {
            #expect(text.contains(line + "\n"))
            #expect(before.contains(line))
        }
    }

    @Test func aNoteWithoutAHeaderGetsOne() throws {
        let manifest = PackManifest(items: [.note(path: "a.md")])
        let text = manifest.writing(into: "Just words.\n")
        #expect(text.hasSuffix("---\nJust words.\n"))
        #expect(PackManifest(parsing: text) == manifest)
    }

    @Test func notAPackIsNotRead() {
        #expect(PackManifest(parsing: "---\ntype: note\n---\nbody") == nil)
        #expect(PackManifest(parsing: "no header") == nil)
        #expect(PackManifest(parsing: "---\ntype: pack\nno end") == nil)
    }

    @Test func linesFromAnotherVersionAreKeptAndNeverRead() throws {
        let text = """
            ---
            type: pack
            items:
              - {"note": "a.md", "someday": true}
              - {"widget": "x"}
              - plain words
              - {"file": "b.pdf", "pages": [0]}
              - {"file": "c.pdf", "pages": [1.5]}
              - {"tag": "vpn", "limit": 0}
            ---

            """
        let manifest = try #require(PackManifest(parsing: text))
        #expect(manifest.items.count == 6)
        #expect(manifest.items.allSatisfy { if case .unknown = $0 { true } else { false } })
        let written = manifest.writing(into: text)
        #expect(written.contains(#"  - {"note": "a.md", "someday": true}"#))
        #expect(written.contains("  - plain words"))
        #expect(PackManifest(parsing: written) == manifest)
    }

    @Test func clientDataClosesWhenItIsNotPlainlyFalse() throws {
        func manifest(_ lines: String) throws -> PackManifest {
            try #require(PackManifest(parsing: "---\ntype: pack\n\(lines)---\n"))
        }
        #expect(try !manifest("").clientData)
        #expect(try !manifest("client_data: false\n").clientData)
        #expect(try !manifest("client_data: \"no\"\n").clientData)
        #expect(try manifest("client_data: true\n").clientData)
        #expect(try manifest("client_data: maybe\n").clientData)
        #expect(try manifest("client_data:\n").clientData)
        #expect(try manifest("client_data: false\nclient_data: true\n").clientData)
        // A near-miss spelling of the key is the key.
        #expect(try manifest("Client_data: true\n").clientData)
        #expect(try manifest("client-data: true\n").clientData)
        #expect(try manifest("clientdata: true\n").clientData)
        #expect(try manifest("CLIENT DATA: true\n").clientData)
        #expect(try !manifest("client-data: false\n").clientData)
        // Writing takes the near-miss line away, so it can't keep the pack closed unseen.
        var open = try manifest("Client-data: true\n")
        open.clientData = false
        let written = open.writing(into: "---\ntype: pack\nClient-data: true\n---\n")
        #expect(PackManifest(parsing: written)?.clientData == false)
    }

    @Test func theListReadsAsObsidianWritesIt() throws {
        let block = try #require(PackManifest(parsing: "---\ntype: pack\nclient_data: true\nallowed_ais:\n  - Claude Code\n  - \"servitor\"\n---\n"))
        #expect(block.allowedAIs == ["Claude Code", "servitor"])
        let flow = try #require(PackManifest(parsing: "---\ntype: pack\nallowed_ais: [claude-code, 'Local Model']\n---\n"))
        #expect(flow.allowedAIs == ["claude-code", "Local Model"])
        #expect(block.lists("claude-code") && block.lists("CLAUDE CODE") && block.lists("Claude_Code") && block.lists("servitor"))
        #expect(!block.lists("other") && !block.lists("") && !block.lists(nil) && !block.lists("-"))
        // A name that only looks like a listed one is not it.
        #expect(!block.lists("-Servitor-") && !block.lists("--claude-code") && !block.lists("servitor-"))
        // A damaged list lists nobody.
        let damaged = try #require(PackManifest(parsing: "---\ntype: pack\nclient_data: true\nallowed_ais: [oops\n---\n"))
        #expect(damaged.allowedAIs.isEmpty && !damaged.lists("oops"))
    }

    @Test func windowsLineEndingsSurvive() throws {
        let text = "---\r\ntype: pack\r\nkeep: me\r\nitems:\r\n  - {\"note\": \"a.md\"}\r\n---\r\nBody\r\n"
        var manifest = try #require(PackManifest(parsing: text))
        #expect(manifest.items == [.note(path: "a.md")])
        manifest.items.append(.tag("#x", limit: nil))
        let written = manifest.writing(into: text)
        #expect(written.hasSuffix("---\r\nBody\r\n"))
        #expect(written.contains("keep: me\r\n"))
        #expect(!written.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(PackManifest(parsing: written) == manifest)
        // A header made for a file that had none ends its lines the same way.
        let new = manifest.writing(into: "Body\r\n")
        #expect(!new.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(PackManifest(parsing: new) == manifest)
    }

    /// Read as "not a pack", a Client data pack would open for every AI.
    @Test func clientDataIsSeenWhateverEndsTheLinesAndTheHeader() throws {
        for (eol, fence) in [("\n", "---"), ("\r\n", "---"), ("\n", "..."), ("\r\n", "..."), ("\n", "--- ")] {
            let text = ["---", "type: pack", "client_data: true", "allowed_ais: [claude-code]", fence, "Body", "---", "More", ""].joined(separator: eol)
            let pack = try #require(PackManifest(parsing: text), "\(eol.utf8.count) \(fence)")
            #expect(pack.clientData && pack.allowedAIs == ["claude-code"])
            let written = pack.writing(into: text)
            #expect(written.hasSuffix(eol + fence + eol + "Body" + eol + "---" + eol + "More" + eol))
            #expect(PackManifest(parsing: written) == pack)
        }
        // An indented end counts when there is no other, and stays as it was.
        let indented = "---\ntype: pack\nclient_data: true\n ---\nBody\n"
        let pack = try #require(PackManifest(parsing: indented))
        #expect(pack.clientData && pack.writing(into: indented).hasSuffix("\n ---\nBody\n"))
        let later = "---\ntype: pack\nnote:\n  ---\nclient_data: true\n---\n"
        #expect(PackManifest(parsing: later)?.clientData == true)
    }

    /// An app that doesn't know "..." reads on to the "---", so what is said
    /// on either side of it can close a pack, and nothing there opens one.
    @Test(arguments: ["\n", "\r\n"]) func clientDataIsSeenOnEitherSideOfTheOtherEnd(eol: String) throws {
        func pack(_ lines: String...) -> PackManifest? { PackManifest(parsing: lines.joined(separator: eol) + eol) }
        #expect(pack("---", "type: pack", "...", "client_data: true", "---", "Body")?.clientData == true)
        #expect(pack("---", "type: pack", "client_data: false", "...", "Client-Data: maybe", "---")?.clientData == true)
        #expect(pack("---", "type: pack", " ...", "client_data: true", " ---", "Body")?.clientData == true)
        #expect(pack("---", "type: pack", "...", "note:", "  ---", "client_data: true", "---", "Body")?.clientData == true)
        let late = try #require(pack("---", "title: x", "...", "type: pack", "client_data: true", "allowed_ais: [claude-code]", "---"))
        #expect(late.clientData && !late.lists("claude-code") && late.items.isEmpty)
        // The rest of a body is only a body.
        #expect(pack("---", "type: pack", "...", "Body", "---", "client_data: true", "---")?.clientData == false)
        #expect(pack("---", "type: pack", "...", "client_data: true", "Body")?.clientData == false)
        #expect(pack("---", "type: pack", "---", "client_data: true", "---")?.clientData == false)
        #expect(pack("---", "title: x", "...", "type: pack", "---") == nil)
        // Writing leaves the body alone, so the pack stays closed.
        let text = ["---", "type: pack", "...", "client_data: true", "---", "Body", ""].joined(separator: eol)
        var open = try #require(PackManifest(parsing: text))
        open.clientData = false
        let written = open.writing(into: text)
        #expect(written.hasSuffix(["...", "client_data: true", "---", "Body", ""].joined(separator: eol)))
        #expect(PackManifest(parsing: written)?.clientData == true)
    }

    @Test func pathsWithOddCharactersRoundTrip() throws {
        let manifest = PackManifest(items: [
            .note(path: "Projects/A \"quoted\" & b/c: d.md"), .table(path: "t.csv", query: "line one\nline \u{1F600} two"),
        ], clientData: false, allowedAIs: ["a\"b"])
        let text = manifest.writing(into: "---\nstay: put\n---\nBody\n")
        #expect(PackManifest(parsing: text) == manifest)
        #expect(text.contains("stay: put\n"))
    }

    @Test func pagesAreSaidInWords() {
        #expect(PackManifest.pagesPhrase([3]) == "page 3")
        #expect(PackManifest.pagesPhrase([3, 4]) == "pages 3 and 4")
        #expect(PackManifest.pagesPhrase([1, 2, 5]) == "pages 1, 2 and 5")
    }
}
