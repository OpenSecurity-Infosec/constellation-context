import ContextVault
import Foundation
import Testing

struct NotePrivacyTests {
    @Test func frontMatterPrivateTrue() {
        #expect(NotePrivacy.isPrivate(text: "---\nprivate: true\n---\nHello\n"))
        #expect(NotePrivacy.isPrivate(MarkdownDocument(parsing: "---\nprivate: TRUE\n---\nHello\n")))
        #expect(!NotePrivacy.isPrivate(text: "---\nprivate: false\n---\nHello\n"))
        #expect(!NotePrivacy.isPrivate(text: "---\ntitle: Hi\n---\nHello\n"))
    }

    @Test func frontMatterTags() {
        #expect(NotePrivacy.isPrivate(text: "---\ntags:\n  - private\n---\nHello\n"))
        #expect(NotePrivacy.isPrivate(text: "---\ntags: [work, private]\n---\nHello\n"))
        #expect(NotePrivacy.isPrivate(text: "---\ntags: work, private\n---\nHello\n"))
        #expect(!NotePrivacy.isPrivate(text: "---\ntags: [work]\n---\nHello\n"))
    }

    @Test func bodyTagOutsideCode() {
        #expect(NotePrivacy.isPrivate(text: "# Title\n\nThis is #private stuff.\n"))
        #expect(!NotePrivacy.isPrivate(text: "# Title\n\nOrdinary notes.\n"))
    }

    @Test func bodyTagInsideCodeIsNotPrivate() {
        #expect(!NotePrivacy.isPrivate(text: "# T\n\n```\n#private\n```\n\ntext\n"))
        #expect(!NotePrivacy.isPrivate(text: "# T\n\n~~~\n#private\n~~~\n"))
        #expect(!NotePrivacy.isPrivate(text: "# T\n\nUse `#private` here.\n"))
        #expect(!NotePrivacy.isPrivate(text: "# T\n\n    #private indented\n"))
        // Still private when a real tag follows code.
        #expect(NotePrivacy.isPrivate(text: "# T\n\n```\n#private\n```\n\n#private for real\n"))
    }

    @Test func brokenFrontMatterFailsClosed() {
        // Unclosed fence with private: true.
        #expect(NotePrivacy.isPrivate(text: "---\nprivate: true\nThis body never closed the header.\n"))
        // Malformed spacing inside a closed header.
        #expect(NotePrivacy.isPrivate(text: "---\nprivate:true\n---\nHello\n"))
        #expect(NotePrivacy.isPrivate(text: "---\ntags: [private\n---\nHello\n"))
        // The word alone in body prose is not a marker.
        #expect(!NotePrivacy.isPrivate(text: "# T\n\nThis note discusses private things.\n"))
    }

    @Test func untaggedSimilarWordsAreNotPrivate() {
        #expect(!NotePrivacy.isPrivate(text: "# T\n\n#privately\n"))
        #expect(!NotePrivacy.isPrivate(text: "---\nprivate: trueish\n---\nHello\n"))
    }
}
