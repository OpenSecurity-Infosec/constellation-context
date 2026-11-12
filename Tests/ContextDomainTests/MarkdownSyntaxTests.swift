@testable import ContextDomain
import Foundation
import Testing

struct MarkdownSyntaxTests {
    func text(_ s: String, _ r: NSRange) -> String { (s as NSString).substring(with: r) }

    func spans(_ s: String, _ kind: MarkdownSpan.Kind) -> [MarkdownSpan] {
        MarkdownSyntax.spans(in: s).filter { $0.kind == kind }
    }

    @Test func headingsOnAnyLine() {
        let s = "Title\n\n### What\n# Big"
        let h3 = spans(s, .heading(3))
        #expect(h3.count == 1)
        #expect(text(s, h3[0].range) == "### What")
        #expect(h3[0].markers.map { text(s, $0) } == ["### "])
        #expect(spans(s, .heading(1)).count == 1)
    }

    @Test func aHashtagIsNotAHeading() {
        #expect(MarkdownSyntax.spans(in: "#tag and #other").isEmpty)
        #expect(MarkdownSyntax.spans(in: "####### seven").isEmpty)
    }

    @Test func aHeadingIsStyledAsSoonAsItsMarkerIsTyped() {
        #expect(spans("###", .heading(3)).count == 1)
        #expect(spans("### ", .heading(3)).count == 1)
    }

    @Test func emphasisAndMarkers() {
        let s = "a **bold** and *it* and _it2_ and ~~gone~~"
        let bold = spans(s, .bold)
        #expect(bold.map { text(s, $0.range) } == ["**bold**"])
        #expect(bold[0].markers.map { text(s, $0) } == ["**", "**"])
        #expect(spans(s, .italic).map { text(s, $0.range) } == ["*it*", "_it2_"])
        #expect(spans(s, .strikethrough).map { text(s, $0.range) } == ["~~gone~~"])
    }

    @Test func boldIsNotAlsoItalic() {
        #expect(spans("**bold**", .italic).isEmpty)
    }

    @Test func snakeCaseAndMultiplicationAreNotItalic() {
        #expect(spans("my_var_name and 2 * 3 * 4", .italic).isEmpty)
    }

    @Test func nothingInsideCodeIsMarkdown() {
        let s = "run `**not bold**` now"
        #expect(spans(s, .code).map { text(s, $0.range) } == ["`**not bold**`"])
        #expect(spans(s, .bold).isEmpty)
    }

    @Test func listsTasksAndQuotes() {
        let s = "- one\n1. two\n- [ ] open\n- [x] done\n> said"
        #expect(spans(s, .listMarker).map { text(s, $0.range) } == ["-", "1.", "-", "-"])
        let open = spans(s, .task(done: false))
        #expect(open.count == 1)
        #expect(open[0].markers.map { text(s, $0) } == ["[ ]"])
        #expect(spans(s, .task(done: true)).map { text(s, $0.range) } == ["[x] done"])
        let quote = spans(s, .quote)
        #expect(quote.map { text(s, $0.range) } == ["> said"])
        #expect(quote[0].markers.map { text(s, $0) } == ["> "])
    }

    @Test func emphasisAfterAListMarker() {
        let s = "* *x*"
        #expect(spans(s, .listMarker).count == 1)
        #expect(spans(s, .italic).map { text(s, $0.range) } == ["*x*"])
    }

    @Test func rules() {
        #expect(spans("a\n---\nb", .rule).count == 1)
        #expect(spans("a\n* * *", .rule).count == 1)
    }

    @Test func fencedCodeHoldsNoOtherSyntax() {
        let s = "x\n```swift\n# not a heading\n```\ny"
        let block = spans(s, .codeBlock)
        #expect(block.count == 1)
        #expect(text(s, block[0].range) == "```swift\n# not a heading\n```")
        #expect(block[0].markers.map { text(s, $0) } == ["```swift", "```"])
        #expect(spans(s, .heading(1)).isEmpty)
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        let s = "x\n```\ncode"
        #expect(spans(s, .codeBlock).map { text(s, $0.range) } == ["```\ncode"])
    }

    @Test func frontmatterIsOneSpan() {
        let s = "---\ntags: [a]\n---\n# Heading"
        #expect(spans(s, .frontmatter).map { text(s, $0.range) } == ["---\ntags: [a]\n---"])
        #expect(spans(s, .rule).isEmpty)
        #expect(spans(s, .heading(1)).count == 1)
    }

    @Test func linksAndWikilinks() {
        let s = "see [[Note]] and ![[pic.png]] and [site](https://x.com) and ![alt](a.png)"
        let links = spans(s, .link)
        #expect(links.map { text(s, $0.range) } == ["[[Note]]", "![[pic.png]]", "[site](https://x.com)", "![alt](a.png)"])
        #expect(links[1].markers.map { text(s, $0) } == ["![[", "]]"])
        #expect(links[2].markers.map { text(s, $0) } == ["[", "](https://x.com)"])
        #expect(links[3].markers.map { text(s, $0) } == ["![", "](a.png)"])
    }

    @Test func rangesAreUTF16() {
        let s = "🦊 fox\n## **héllo**"
        let bold = spans(s, .bold)
        #expect(bold.map { text(s, $0.range) } == ["**héllo**"])
    }

    @Test func crlfLineEndings() {
        let s = "# One\r\n## Two"
        #expect(spans(s, .heading(1)).map { text(s, $0.range) } == ["# One"])
        #expect(spans(s, .heading(2)).map { text(s, $0.range) } == ["## Two"])
    }
}

struct MarkdownFormatTests {
    func run(_ format: MarkdownFormat, _ text: String, _ selection: NSRange) -> (String, NSRange) {
        let edit = format.edit(in: text, selection: selection)
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        return (result, edit.selection)
    }

    @Test func boldWrapsAndUnwraps() {
        let (wrapped, sel) = run(.bold, "a word here", NSRange(location: 2, length: 4))
        #expect(wrapped == "a **word** here")
        #expect(sel == NSRange(location: 4, length: 4))
        let (back, sel2) = run(.bold, wrapped, sel)
        #expect(back == "a word here")
        #expect(sel2 == NSRange(location: 2, length: 4))
    }

    @Test func boldWithNoSelectionPutsTheCaretBetween() {
        let (text, sel) = run(.bold, "ab", NSRange(location: 1, length: 0))
        #expect(text == "a****b")
        #expect(sel == NSRange(location: 3, length: 0))
    }

    @Test func italicDoesNotUnwrapBold() {
        let (text, _) = run(.italic, "**word**", NSRange(location: 2, length: 4))
        #expect(text == "***word***")
    }

    @Test func aSelectionWithItsOwnMarkersUnwraps() {
        let (text, _) = run(.code, "x `y` z", NSRange(location: 2, length: 3))
        #expect(text == "x y z")
    }

    @Test func headingsSetToggleAndReplace() {
        let (h2, caret) = run(.heading2, "What", NSRange(location: 4, length: 0))
        #expect(h2 == "## What")
        #expect(caret == NSRange(location: 7, length: 0))
        #expect(run(.heading1, "## What", NSRange(location: 0, length: 0)).0 == "# What")
        #expect(run(.heading2, "## What", NSRange(location: 7, length: 0)).0 == "What")
        #expect(run(.body, "### What", NSRange(location: 8, length: 0)).0 == "What")
    }

    @Test func onlyTheCaretLineChanges() {
        let text = "one\ntwo\nthree"
        #expect(run(.heading1, text, NSRange(location: 5, length: 0)).0 == "one\n# two\nthree")
    }

    @Test func listCommandsCoverEverySelectedLine() {
        let text = "a\nb\nc\n"
        let (bullets, sel) = run(.bullet, text, NSRange(location: 0, length: 3))
        #expect(bullets == "- a\n- b\nc\n")
        #expect(sel == NSRange(location: 0, length: 7))
        #expect(run(.bullet, bullets, NSRange(location: 0, length: 7)).0 == "a\nb\nc\n")
        #expect(run(.task, "- a", NSRange(location: 3, length: 0)).0 == "- [ ] a")
        #expect(run(.task, "- [x] a", NSRange(location: 7, length: 0)).0 == "a")
        #expect(run(.quote, "said", NSRange(location: 0, length: 0)).0 == "> said")
    }

    @Test func nestedListsKeepTheirIndent() {
        #expect(run(.task, "  - a", NSRange(location: 5, length: 0)).0 == "  - [ ] a")
    }

    @Test func theCaretNeverLandsInsideAPrefix() {
        let (_, caret) = run(.body, "### What", NSRange(location: 1, length: 0))
        #expect(caret == NSRange(location: 0, length: 0))
    }
}
