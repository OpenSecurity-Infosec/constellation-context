import ContextDomain
import Foundation
import Testing

@Suite struct MarkdownTableTests {
    private func cells(_ line: String) -> [String] {
        let text = line as NSString
        return MarkdownTable.read(text, NSRange(location: 0, length: text.length)).cells.map { text.substring(with: $0.words) }
    }

    @Test func aRowIsItsCells() {
        #expect(cells("| Host | Port |") == ["Host", "Port"])
        #expect(cells("Host | Port\n") == ["Host", "Port"])
        #expect(cells("|a||c|\r\n") == ["a", "", "c"])
        #expect(cells("  | a |  ") == ["a"])
        #expect(cells("| a \\| b | `x | y` | [[n\\|w]] |") == ["a \\| b", "`x | y`", "[[n\\|w]]"], "an escaped bar and one in code are no border")
        #expect(cells("| | |") == ["", ""])
        #expect(cells("|") == [""])
    }

    @Test func eachCellKnowsItsPlace() {
        let text = "| Host |  Port |" as NSString, line = MarkdownTable.read(text, NSRange(location: 0, length: text.length))
        #expect(line.bars == [0, 7, 15])
        #expect(line.cells.map(\.bar) == [0, 7])
        #expect(line.cells.map(\.words) == [NSRange(location: 2, length: 4), NSRange(location: 10, length: 4)])
        #expect(line.cells.map(MarkdownTable.end) == [6, 14])
        let empty = MarkdownTable.read("|   | b |", NSRange(location: 0, length: 9))
        #expect(MarkdownTable.end(of: empty.cells[0]) == 2, "after the first space")
    }

    @Test func aTableIsAHeadALineOfDashesAndRows() {
        func tables(_ text: String) -> [String] {
            let text = text as NSString
            return MarkdownTable.tables(in: text, NSRange(location: 0, length: text.length)).map { text.substring(with: $0) }
        }
        let table = "| a | b |\n| --- | :-: |\n| 1 | 2 |\n"
        #expect(tables(table) == [table])
        #expect(tables("words | with a bar\n\n" + table + "\nmore\n" + table) == [table, table])
        #expect(tables("a | b\n--- | ---") == ["a | b\n--- | ---"], "without rows, and without a line break")
        #expect(tables("a | b\n1 | 2\n").isEmpty)
        #expect(tables("a\n|---|\n").isEmpty, "no bar in the head")
        #expect(tables("|---|\n|---|\n").isEmpty)
        #expect(tables("a | b\n-----\n").isEmpty, "a line of dashes is a rule")
        #expect(tables("> | a | b |\n> | --- | --- |\n").isEmpty)
        #expect(tables(table + "words\n| 3 | 4 |\n") == [table], "a line without a bar is the end of it")
    }

    @Test func theColonsSayHowAColumnStands() {
        let text = "|---|:--|:-:|--:| :- |" as NSString
        #expect(MarkdownTable.alignments(text, rule: NSRange(location: 0, length: text.length)) == [.left, .left, .center, .right, .left])
    }

    @Test func theHeadOfATableIsNoTitle() {
        #expect(CanvasTypography.titleRange(in: "| a | b |\n|---|---|\n") == nil)
        #expect(CanvasTypography.titleRange(in: "a | b\nwords") == NSRange(location: 0, length: 6))
    }
}
