import Testing
@testable import ContextApp

@MainActor
@Suite struct LibraryLinkTests {
    @Test func linksPreserveSourceAndSkipEmbeds() {
        let text = "[[Folder/Note#Heading|Alias]] ![[image.png]]"
        #expect(CanvasReader.wikiTargets(text) == ["Folder/Note#Heading|Alias"])
        let rendered = CanvasReader.linkedMarkdown(text)
        #expect(rendered.contains("[Alias](context-wiki://"))
        #expect(rendered.contains("![[image.png]]"))
        #expect(CanvasReader.linkedMarkdown("ordinary text") == "ordinary text")
    }

    /// What the reading view takes for a heading and for code.
    @Test func headingsAndCodeWhileReading() {
        #expect(CanvasReader.heading("## Findings")?.level == 2 && CanvasReader.heading("## Findings")?.words == "Findings")
        #expect(CanvasReader.heading("#\tTabbed")?.words == "Tabbed")
        #expect(CanvasReader.heading("#tag") == nil && CanvasReader.heading("####### seven") == nil && CanvasReader.heading("words") == nil)
        #expect(CanvasReader.fenced(["a", "```sh", "# no heading", "~~~", "```", "# one", "~~~~", "```", "~~~", "~~~~", "b"]) == [1, 2, 3, 4, 6, 7, 8, 9])
        #expect(CanvasReader.fenced(["```inline``` code", "b", "~~struck~~"]).isEmpty)
    }
}
