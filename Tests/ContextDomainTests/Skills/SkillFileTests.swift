import Foundation
import Testing
@testable import ContextDomain

/// The Agent Skills file format: read the way a real YAML reader reads it, and
/// judged by the format's own rules.
@Suite struct SkillFileTests {
    private func file(_ header: String, body: String = "# Body\n") -> SkillFile? {
        SkillFile(parsing: "---\n" + header + "---\n" + body)
    }

    /// The expected values were worked out by PyYAML (a YAML reader that is
    /// not ours) for these very headers, and written down here.
    @Test func readsTheHeadersAsAYAMLReaderDoes() throws {
        struct Case { let header: String; let name: String; let description: String; let metadata: [String: String] }
        let cases: [Case] = [
            Case(header: """
                 name: client-report
                 description: Write a client report the way we do it. Use for reports, retests and summaries.
                 metadata:
                   context-tags: "report retest"
                   context-folders: "Clients/"

                 """, name: "client-report",
                 description: "Write a client report the way we do it. Use for reports, retests and summaries.",
                 metadata: ["context-tags": "report retest", "context-folders": "Clients/"]),
            Case(header: """
                 name: severity-words
                 description: >
                   One meaning for each rating.
                   Use when writing findings.

                   Second paragraph.
                 metadata:
                   context-tags: severity

                 """, name: "severity-words",
                 description: "One meaning for each rating. Use when writing findings.\nSecond paragraph.",
                 metadata: ["context-tags": "severity"]),
            Case(header: "name: lit\ndescription: |\n  line one\n  line two\n", name: "lit", description: "line one\nline two", metadata: [:]),
            Case(header: "name: single-q\ndescription: 'It''s the skill: use it'\nmetadata:\n  context-tags: 'a, b'\n",
                 name: "single-q", description: "It's the skill: use it", metadata: ["context-tags": "a, b"]),
            Case(header: """
                 name: double-q
                 description: "Say \\"hi\\": then go"
                 license: MIT
                 metadata:
                   context-folders: "Clients/, Projects/Larkspur"
                   author: Larkspur Ltd

                 """, name: "double-q", description: "Say \"hi\": then go",
                 metadata: ["context-folders": "Clients/, Projects/Larkspur", "author": "Larkspur Ltd"]),
            Case(header: "name: wrap\ndescription: first part\n  second part\n", name: "wrap", description: "first part second part", metadata: [:]),
            Case(header: "name: with-comment # trailing\ndescription: Has a note # not part of it\n", name: "with-comment", description: "Has a note", metadata: [:]),
        ]
        for item in cases {
            let parsed = try #require(file(item.header), "\(item.name)")
            #expect(parsed.name == item.name)
            #expect(parsed.description == item.description, "\(item.name)")
            #expect(parsed.metadata == item.metadata, "\(item.name)")
            #expect(parsed.isValid(folder: item.name), "\(item.name)")
        }
    }

    @Test func aSkillFromTheClientReportExampleIsValid() throws {
        let text = """
        ---
        name: client-report
        description: Write a client report the way we do it. Use for reports, retests and summaries.
        metadata:
          context-tags: "report retest"
          context-folders: "Clients/"
        ---

        ## Lead with what it means

        Say in two sentences what someone could do to the client and how hard it would be.
        """
        let parsed = try #require(SkillFile(parsing: text))
        #expect(parsed.problems(folder: "client-report").isEmpty)
        #expect(parsed.contextTags == ["report", "retest"])
        #expect(parsed.contextFolders == ["Clients"])
        #expect(parsed.rule == SkillRule(name: "client-report", tags: ["report", "retest"], folders: ["Clients"]))
        #expect(parsed.body.contains("Lead with what it means"))
    }

    @Test func noFrontMatterMeansNoSkillFile() {
        #expect(SkillFile(parsing: "# Just a note\n") == nil)
        #expect(SkillFile(parsing: "---\nname: open-ended\n") == nil)
        #expect(SkillFile(parsing: "") == nil)
    }

    @Test func windowsLineEndingsAndABOMAreRead() throws {
        let parsed = try #require(SkillFile(parsing: "\u{FEFF}---\r\nname: crlf\r\ndescription: Works.\r\n---\r\nBody\r\n"))
        #expect(parsed.name == "crlf" && parsed.description == "Works.")
        #expect(parsed.body == "Body\n")
    }

    @Test(arguments: [
        ("a", true), ("client-report", true), ("a1-b2", true), ("Client-report", false), ("client--report", false),
        ("-client", false), ("client-", false), ("client report", false), ("client_report", false), ("", false),
        (String(repeating: "a", count: 64), true), (String(repeating: "a", count: 65), false), ("клиент", true), ("Клиент", false),
    ])
    func nameRules(name: String, valid: Bool) {
        #expect(SkillFile.isSkillName(name) == valid)
    }

    @Test func problemsAreFoundByTheFormatsRules() throws {
        func problems(_ header: String, folder: String?) throws -> [SkillFile.Problem] {
            try #require(file(header)).problems(folder: folder)
        }
        #expect(try problems("description: Does it.\n", folder: "x") == [.noName])
        #expect(try problems("name: Bad_Name\ndescription: Does it.\n", folder: nil) == [.nameBadCharacters])
        #expect(try problems("name: other\ndescription: Does it.\n", folder: "folder-name") == [.nameNotFolder])
        let long = String(repeating: "a", count: 65)
        #expect(try problems("name: \(long)\ndescription: Does it.\n", folder: nil) == [.nameTooLong])
        #expect(try problems("name: x\n", folder: "x") == [.noDescription])
        #expect(try problems("name: x\ndescription: \(String(repeating: "d", count: 1_024))\n", folder: "x").isEmpty)
        #expect(try problems("name: x\ndescription: \(String(repeating: "d", count: 1_025))\n", folder: "x") == [.descriptionTooLong])
        // Text values only.
        #expect(try problems("name: x\ndescription: d\nmetadata:\n  deep:\n    inner: 1\n", folder: "x") == [.metadataNotText])
        #expect(try problems("name: x\ndescription: d\nmetadata:\n  list: [a, b]\n", folder: "x") == [.metadataNotText])
        #expect(try problems("name: x\ndescription: d\nmetadata: [a]\n", folder: "x") == [.metadataNotText])
        #expect(try problems("name: x\ndescription: d\nmetadata:\n  n: 3\n", folder: "x").isEmpty)
    }

    @Test func aLongFileOnlyAdvises() throws {
        let text = "---\nname: x\ndescription: d\n---\n" + String(repeating: "line\n", count: 600)
        let parsed = try #require(SkillFile(parsing: text))
        #expect(parsed.problems(folder: "x") == [.longFile])
        #expect(parsed.isValid(folder: "x"))
        #expect(!SkillFile.Problem.longFile.isBlocking && SkillFile.Problem.noName.isBlocking)
    }

    @Test func tagsAndFoldersAreCleaned() throws {
        let parsed = try #require(file("""
        name: x
        description: d
        metadata:
          context-tags: "#Report, retest  #report"
          context-folders: "/Clients/, Projects/Larkspur Work/"

        """))
        #expect(parsed.contextTags == ["report", "retest"])
        // A comma means folders may have spaces in their names.
        #expect(parsed.contextFolders == ["Clients", "Projects/Larkspur Work"])
        let spaced = try #require(file("name: x\ndescription: d\nmetadata:\n  context-folders: \"Clients/ Notes/\"\n"))
        #expect(spaced.contextFolders == ["Clients", "Notes"])
        #expect(try #require(file("name: x\ndescription: d\n")).contextTags.isEmpty)
    }

    @Test func theWritersTextIsBlackedOutBeforeItIsCut() throws {
        let key = "password: Zebra-41x-Lamp"
        let lines = (0..<400).map { "Step \($0) of the way we do it." }
        let parsed = try #require(SkillFile(parsing: "---\nname: x\ndescription: d\n---\n" + key + "\n" + lines.joined(separator: "\n")))
        let text = parsed.textForWriter(maxTokens: 600)
        #expect(!text.contains("Zebra-41x-Lamp"))
        #expect(text.contains(BlackOut.mark))
        #expect(SkillFile.tokens(in: text) <= 600)
        // Cut between lines only.
        #expect(text.split(separator: "\n").dropFirst().allSatisfy { $0.hasPrefix("Step ") && $0.hasSuffix("do it.") })
        #expect(text.contains("Step 0 of"))
        #expect(!text.contains("Step 399"))
        // A cap too small for one line gives nothing, and never half a line.
        #expect(parsed.textForWriter(maxTokens: 2).isEmpty)
        #expect(parsed.textForWriter(maxTokens: 0).isEmpty)
        // The whole file, when it fits.
        let small = try #require(SkillFile(parsing: "---\nname: x\ndescription: d\n---\nOne.\nTwo.\n"))
        #expect(small.textForWriter() == "One.\nTwo.")
    }
}
