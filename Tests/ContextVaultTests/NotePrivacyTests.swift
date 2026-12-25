import ContextVault
import Foundation
import Testing

struct NotePrivacyTests {
    @Test(arguments: [
        // Any case
        "#Private", "#PRIVATE", "a #private note", "#private/clients", "#private/",
        // Next to punctuation
        "**#private**", ",#private", ">#private", "_#private_", "(#private)", "#private.", "#private:",
        "#private- keep", "—#private", "🔒#private", "#private🔒", "https://example.com, #private",
        "<https://example.com>#private", "https://example.com\n#private",
        // Nested lists and code
        "- a\n    - #private", "- a\n\t- #private", "    #private", "`#private`", "```\n#private\n```",
        "```npm i```\n\n#private", "````\n```\n````\n#private", "```\n```swift\n```\n#private", "//#private",
        "#privateer and #private",
    ])
    func tagInTextIsPrivate(_ text: String) {
        #expect(NotePrivacy.isPrivate(text: text))
        #expect(NotePrivacy.isPrivate(text: "# Title\n\n" + text + "\n\nMore.\n"))
    }

    /// Every alignment, since the scan looks at every seventh byte.
    @Test func tagIsFoundAtEveryOffset() {
        for pad in 0..<15 {
            #expect(NotePrivacy.isPrivate(text: String(repeating: " ", count: pad) + "#private"))
        }
    }

    @Test(arguments: [
        // The key
        "private: true", "private: TRUE", "Private: yes", "private: on", "private: 1", "private: y", "private: \"true\"",
        "\"private\": true", "'private': true", "private:true", "private : true", "private: true # note",
        "private: maybe", "private:\n  true", "private: false\nprivate: true", "{title: a, private: true}",
        "private = true", "private true", "meta:\n  private: true",
        // Tags
        "tags: private", "tags: work, private", "tags: work private", "tags: [work, private]", "tags: [Private]",
        "\"tags\": [private]", "tags: [\"private\"]", "Tags: [private/clients]", "tag: private",
        "tags:\n  - private", "tags:\n- work\n- private", "tags:\n  - private/clients", "tags:\n  - private # note",
        "tags:\n  - \"private\"", "tags: [\n  work,\n  private\n]", "tags: [\nwork,\nprivate\n]", "tags: [private",
        "tags:\n\n  - work\n\n  - private", "tags:\n  -private", "tags: [\"c #\", private]", "{tags: [work, private]}",
        "tags:\nwork, private",
    ])
    func headerIsPrivate(_ yaml: String) {
        let closed = "---\ntitle: Hi\n\(yaml)\n---\nHello\n"
        #expect(NotePrivacy.isPrivate(text: closed))
        #expect(NotePrivacy.isPrivate(MarkdownDocument(parsing: closed)))
        #expect(NotePrivacy.isPrivate(data: Data(closed.utf8)))
        #expect(NotePrivacy.isPrivate(text: closed.replacingOccurrences(of: "\n", with: "\r\n")))
        #expect(NotePrivacy.isPrivate(text: closed.replacingOccurrences(of: "\n", with: "\r")))
        #expect(NotePrivacy.isPrivate(text: "\u{FEFF}" + closed))
    }

    @Test(arguments: ["private: true", "tags:\n  - private"], [
        "--- \nX\n---\nHello", "---\nX\n--- \nHello", "\n---\nX\n---\nHello", " \n\n---\nX\n---\nHello",
        "----\nX\n----\nHello", "—-\nX\n—-\nHello", "+++\nX\n+++\nHello", " ---\nX\n---\nHello",
        "---\nX\nHello there", "---\n\nX\nHello there", "\u{FEFF}---\n\nX\nHello there", "\u{FEFF}\n---\nX\n---\n",
        "---\r\nX\r\n\r\nHello there", "---\rX\r---\rHello", "---\n---\nX\n---\nHello", "X\n---\nHello",
        "---\ntitle: a\n  ---\nX\n---\nHello", "---\ntitle: a\n----\nX\n---\nHello", "--- X\n---\nHello",
    ])
    func damagedHeaderIsReadGenerously(_ yaml: String, _ shape: String) {
        #expect(NotePrivacy.isPrivate(text: shape.replacingOccurrences(of: "X", with: yaml)))
    }

    @Test func headerWithNoFencesNeedsAPlainYes() {
        #expect(NotePrivacy.isPrivate(text: "private: true\n\nHello\n"))
        #expect(!NotePrivacy.isPrivate(text: "Private: the story of a company\n\nHello\n"))
    }

    @Test(arguments: [
        "", "Hello", "#", "private", "This note discusses private things.", "Private: a word in a sentence.",
        "#privateer", "#privately", "#private-ish", "#private_notes", "#private2", "#privateé", "#work/private",
        "page#private", "café#private", "/#private", "https://example.com/#private", "https://example.com/a?b=#private",
        "[link](#private)", "[[Note#private]]", "# private", "privat", "#privat",
        "---\nprivate: false\n---\nHello", "---\nprivate: No\n---\n", "---\nprivate: off\n---\n", "---\nprivate: 0\n---\n",
        "---\nprivate:\n---\nHello", "---\nprivate: \"\"\n---\n", "---\nprivate: 'false' # for now\n---\n",
        "---\nprivate: false #note\n---\n", "---\nprivate:\ntitle: Hi\n---\n", "---\nprivate: # not yet\n---\n",
        "---\nprivacy: high\nprivate_key: a\nis-private: true\n---\n", "---\n# private: true\n---\n",
        "---\ntitle: private\n---\n", "---\ncategory:\n  - private\n---\n",
        "---\ntags: [privateer]\n---\n", "---\ntags: [work/private, not-private]\n---\n",
        "---\ntags: [work]\ntitle: private matters\n---\n", "---\ntags:\n  - work\ntitle: private\n---\nA private word.\n",
        // A horizontal rule
        "---\n\nA private matter.\n\n---\n\nMore on private life.\n", "Hello\n\n---\n\nprivate: true\n",
        "---\ntags:\n  - work\n\nThis body is not private at all.\n",
    ])
    func staysPublic(_ text: String) {
        #expect(!NotePrivacy.isPrivate(text: text))
        #expect(!NotePrivacy.isPrivate(data: Data(text.utf8)))
    }

    @Test func bytesThatAreNotUTF8ArePrivate() throws {
        #expect(NotePrivacy.isPrivate(data: Data([0x63, 0x61, 0x66, 0xE9])))
        let text = "---\nprivate: true\n---\nHello\n"
        for encoding: String.Encoding in [.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian] {
            #expect(NotePrivacy.isPrivate(data: try #require(text.data(using: encoding))))
        }
        #expect(!NotePrivacy.isPrivate(data: Data()))
    }

    @Test func fileThatCannotBeReadIsPrivate() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "note.md")
        #expect(NotePrivacy.isPrivate(contentsOf: file), "missing")
        #expect(NotePrivacy.isPrivate(contentsOf: folder), "a folder")
        try Data("Hello\n".utf8).write(to: file)
        #expect(!NotePrivacy.isPrivate(contentsOf: file))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(NotePrivacy.isPrivate(contentsOf: file), "no permission")
    }

    /// Repeated near misses must not make the check quadratic.
    /// Four times the text may take about four times the work, not sixteen.
    @Test func hostileTextStaysQuick() {
        func cost(_ text: String) -> Double {
            (0..<3).map { _ in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                #expect(!NotePrivacy.isPrivate(text: text))
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
            }.min() ?? 0
        }
        func link(_ count: Int) -> String { "https://" + String(repeating: "a#private-x", count: count) }
        func header(_ count: Int) -> String { "---\n" + String(repeating: "a private line\n", count: count) }
        #expect(cost(link(40_000)) < 10 * cost(link(10_000)))
        #expect(cost(header(40_000)) < 10 * cost(header(10_000)))
    }
}
