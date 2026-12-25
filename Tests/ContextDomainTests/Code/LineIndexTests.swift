import ContextDomain
import Testing

/// Following edits is tested in `CodeHighlighterTests`.
@Suite struct LineIndexTests {
    @Test func everyKindOfBreak() {
        #expect(LineIndex(text: "one\ntwo\nthree").starts == [0, 4, 8])
        #expect(LineIndex(text: "a\r\nb\r\nc").starts == [0, 3, 6])
        #expect(LineIndex(text: "a\rb\rc").starts == [0, 2, 4])
        #expect(LineIndex(text: "a\u{2028}b").starts == [0])
        #expect(LineIndex(text: "a\n").starts == [0, 2])
        #expect(LineIndex(text: "").starts == [0])
    }

    @Test func lineAtAnOffset() {
        let lines = LineIndex(text: "one\ntwo\n")
        #expect([0, 3, 4, 7, 8, 99].map(lines.line(at:)) == [0, 0, 1, 1, 2, 2])
    }
}
