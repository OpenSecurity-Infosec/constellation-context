import ContextDomain
import Foundation
import Testing

@Suite struct CanvasTypographyTests {
    @Test func aProseNotesFirstLineIsItsTitle() {
        let text = "Q3 planning\nconfirm scope\nship it"
        let range = CanvasTypography.titleRange(in: text)
        #expect(range == NSRange(location: 0, length: 12), "the title includes its line break")
        #expect(CanvasTypography.titleRange(in: "Just one line") == NSRange(location: 0, length: 13))
    }

    @Test func legacyWordsAreProseAndBlankFirstLinesGetNoTitle() {
        #expect(CanvasTypography.titleRange(in: "math\n2 + 2") == NSRange(location: 0, length: 5))
        #expect(CanvasTypography.titleRange(in: "List\n- a") == NSRange(location: 0, length: 5))
        #expect(CanvasTypography.titleRange(in: "\nbody only") == nil)
        #expect(CanvasTypography.titleRange(in: "   \nbody") == nil)
        #expect(CanvasTypography.titleRange(in: "") == nil)
        #expect(CanvasTypography.isProse("sum\n1\n2"))
        #expect(CanvasTypography.isProse("mathematics is fun"))
    }
}

@Suite struct PageLayoutTests {
    @Test func theDesignsNumbersAtEighteen() {
        let layout = CanvasTypography.page(width: 1178, height: 758, textSize: 18)
        #expect(abs(layout.column - 640) < 0.01)
        #expect(abs(layout.sideInset - 269) < 0.01, "(1178 - 640) / 2 inside the border")
        #expect(layout.titleTop == 96)
        #expect(CanvasTypography.titleScale * 18 == 36)
        #expect(CanvasTypography.titleLineHeight * 18 == 46)
        #expect(CanvasTypography.bodyLineHeight * 18 == 28)
        #expect(CanvasTypography.paragraphSpacing * 18 == 10)
        #expect(CanvasTypography.titleSpacing * 18 == 30)
    }

    @Test func theColumnScalesWithTheText() {
        #expect(abs(CanvasTypography.page(width: 2000, height: 800, textSize: 27).column - 960) < 0.01)
        #expect(abs(CanvasTypography.page(width: 2000, height: 800, textSize: 12).column - 426.67) < 0.01)
    }

    @Test func neverCloserThanThirtyTwoToTheSides() {
        let narrow = CanvasTypography.page(width: 500, height: 800, textSize: 18)
        #expect(narrow.sideInset == 32 && narrow.column == 436)
        let tiny = CanvasTypography.page(width: 40, height: 800, textSize: 18)
        #expect(tiny.column == 0)
    }

    @Test func aShortWindowGetsLessTopSpace() {
        let heights: [CGFloat] = [900, 640, 500, 400, 200]
        let tops = heights.map { CanvasTypography.page(width: 900, height: $0, textSize: 18).titleTop }
        #expect(tops == [96, 96, 36, 36, 36])
        #expect(CanvasTypography.page(width: 900, height: 600, textSize: 18).titleTop == 76)
        #expect(zip(tops, tops.dropFirst()).allSatisfy { $0 >= $1 }, "never grows as the window shrinks")
    }
}

struct PropertiesTests {
    @Test func theTitleIsBelowTheProperties() {
        let text = "---\ntags: [a]\n---\n\n# Title\nbody" as NSString
        #expect(CanvasTypography.propertiesRange(in: text) == NSRange(location: 0, length: 18))
        #expect(CanvasTypography.titleRange(in: text as String) == text.range(of: "# Title\n"))
        #expect(CanvasTypography.titleRange(in: "---\na: b\n---\n") == nil)
        #expect(CanvasTypography.titleRange(in: "---\r\na: b\r\n---\r\nTitle") == NSRange(location: 16, length: 5))
    }

    @Test(arguments: ["---", "---\n", "---\n\nwords\n---\n", "---\nnever: closed", "----\na: b\n---\n", "# Title\n---\na: b\n---\n", ""])
    func aRuleIsNoProperties(text: String) {
        #expect(CanvasTypography.propertiesRange(in: text as NSString) == nil)
    }
}
