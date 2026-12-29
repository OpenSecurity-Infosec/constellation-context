import ContextDomain
import Foundation
import Testing

@Suite struct URLSchemeTests {
    @Test func openParses() {
        #expect(URLScheme.parse(URL(string: "context://open")!) == .open)
    }

    @Test func newWithText() {
        let intent = URLScheme.parse(URL(string: "context://new?text=hello%20world")!)
        #expect(intent == .newNote(text: "hello world"))
    }

    @Test func newWithoutText() {
        #expect(URLScheme.parse(URL(string: "context://new")!) == .newNote(text: nil))
    }

    @Test func searchNeedsQuery() {
        #expect(URLScheme.parse(URL(string: "context://search?query=milk")!) == .search(query: "milk"))
        #expect(URLScheme.parse(URL(string: "context://search")!) == nil)
    }

    @Test func appendNeedsText() {
        #expect(URLScheme.parse(URL(string: "context://append?text=more")!) == .append(text: "more"))
        #expect(URLScheme.parse(URL(string: "context://append")!) == nil)
    }

    @Test func rejectsOtherSchemes() {
        #expect(URLScheme.parse(URL(string: "https://example.com")!) == nil)
        #expect(URLScheme.parse(URL(string: "context://bogus")!) == nil)
    }
}

@Suite struct ShowNoteURLTests {
    @Test func displayLabelCannotAddOtherParameters() throws {
        let label = "A+B & C #1"
        let url = try #require(NotePath.showURL("Scratch/demo.md", openedBy: label))
        #expect(URLScheme.parse(url) == .show(path: "Scratch/demo.md", openedBy: label))
        for query in ["by=", "by=a%0Ab", "by=a&By=b", "by=a&text=b", "by=abc%00"] {
            let bad = try #require(URL(string: "context://show?path=Scratch/a.md&" + query))
            #expect(URLScheme.parse(bad) == nil)
        }
        #expect(URLScheme.parse(try #require(URL(string: "context://open?by=a"))) == nil)
    }

    @Test func showNeedsASafePath() {
        let path = "Scratch/2026-12-24 142500.md"
        #expect(URLScheme.parse(NotePath.showURL(path)!) == .show(path: path))
    }

    @Test(arguments: [
        "Scratch/plain.md",
        "Scratch/with space.md",
        "Scratch/plus+sign.md",
        "Scratch/amp&ersand.md",
        "Scratch/hash#tag.md",
        "Scratch/percent%sign.md",
        "Scratch/emoji 😀.md",
        "Scratch/雪だるま.md",
        "Scratch/café.md",
        "Scratch/cafe\u{301}.md",
        "Projects/My Project/docs/a+b & c#d%e 😀.md",
        "Projects/雪/context.md",
    ])
    func showRoundTrips(path: String) {
        let url = NotePath.showURL(path)
        #expect(url != nil)
        #expect(url.flatMap(URLScheme.parse) == .show(path: path))
    }

    @Test func showURLIsNilForUnsafePaths() {
        for path in ["/etc/x.md", "../x.md", "Scratch/../../x.md", ".context/x.md",
                     ".trash/x.md", "Scratch/.hidden.md", "Scratch/x.txt", "x.md",
                     "Scratch//x.md", "Scratch/", ""] {
            #expect(NotePath.showURL(path) == nil, "\(path) must not build a link")
            #expect(!NotePath.isSafe(path))
        }
    }

    @Test(arguments: [
        "context://show", "context://show?path=", "context://show?path=/etc/x.md",
        "context://show?path=Scratch/../../x.md", "context://show?path=.context/x.md",
        "context://show?path=.trash/x.md", "context://show?path=Scratch/x.txt",
        "context://show?path=Scratch/x.md&path=Scratch/y.md",
        "context://show?path=Scratch/x.md&PATH=Scratch/y.md",
        "context://show?path=Scratch/x.md&text=hi",
        "context://show?text=hi",
        "context://show?path",
        "context://open?path=Scratch/x.md",
        "context://new?text=hi&path=Scratch/x.md",
        "context://search?query=hi&path=Scratch/x.md",
        "context://append?text=hi&path=Scratch/x.md",
    ])
    func showRejects(value: String) {
        #expect(URLScheme.parse(URL(string: value)!) == nil)
    }

    @Test func oldLinksBehaveExactlyAsBefore() {
        #expect(URLScheme.parse(URL(string: "context://open")!) == .open)
        #expect(URLScheme.parse(URL(string: "context://new?text=hello%20world")!) == .newNote(text: "hello world"))
        #expect(URLScheme.parse(URL(string: "context://search?query=milk")!) == .search(query: "milk"))
        #expect(URLScheme.parse(URL(string: "context://append?text=more")!) == .append(text: "more"))
        // A bare `+` stays a plus (URLComponents semantics), never a space.
        #expect(URLScheme.parse(URL(string: "context://show?path=Scratch/a+b.md")!) == .show(path: "Scratch/a+b.md"))
        #expect(URLScheme.parse(URL(string: "context://new?text=a+b")!) == .newNote(text: "a+b"))
    }
}

@Suite struct URLSchemeEdgeTests {
    @Test func decoding() {
        #expect(URLScheme.parse(URL(string: "context://new?text=%E9%9B%AA%20%F0%9F%98%80%26%25%2B")!) == .newNote(text: "雪 😀&%+"))
        #expect(URLScheme.parse(URL(string: "context://new?text=%2520")!) == .newNote(text: "%20"))
        #expect(URLScheme.parse(URL(string: "context://new?text=")!) == .newNote(text: ""))
        #expect(URLScheme.parse(URL(string: "context://search?query=")!) == .search(query: ""))
    }
    @Test(arguments: ["context://append?text=", "context://open?id=missing", "context://new?text=a&text=b", "context://open/unknown", "context://open#fragment", "context://new?text", "context://search", "context://append"])
    func invalid(value: String) {
        #expect(URLScheme.parse(URL(string: value)!) == nil)
    }
}
