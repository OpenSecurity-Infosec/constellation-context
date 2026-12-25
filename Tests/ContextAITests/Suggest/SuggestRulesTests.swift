@testable import ContextAI
import Foundation
import Testing

struct MomentCase {
    var name: String
    var before: String
    var after: String = ""
    var expected: SuggestMoment
    /// Whole document (before + after) when the shape matters.
    var document: String? = nil
}

@Suite struct SuggestRulesTests {
    static let cases: [MomentCase] = [
        // Sentence end.
        .init(name: "plain stop", before: "Done.", expected: .sentenceEnd),
        .init(name: "stop space", before: "Done. ", expected: .sentenceEnd),
        .init(name: "exclaim", before: "It worked!", expected: .sentenceEnd),
        .init(name: "question", before: "Really?", expected: .sentenceEnd),
        .init(name: "straight quote", before: "She said \"go.\"", expected: .sentenceEnd),
        .init(name: "curly quote", before: "She said “go.”", expected: .sentenceEnd),
        .init(name: "closing bracket", before: "(It worked.)", expected: .sentenceEnd),
        .init(name: "bracket after exclaim", before: "Wow!)", expected: .sentenceEnd),
        .init(name: "chinese full stop", before: "今天结束了。", expected: .sentenceEnd),
        .init(name: "chinese exclaim", before: "太好了！", expected: .sentenceEnd),
        .init(name: "chinese question", before: "你好了吗？", expected: .sentenceEnd),
        .init(name: "japanese full stop", before: "今日は終わりました。", expected: .sentenceEnd),
        .init(name: "japanese exclaim", before: "すごい！", expected: .sentenceEnd),
        .init(name: "arabic question mark", before: "كيف حالك؟", expected: .sentenceEnd),
        .init(name: "german stop", before: "Das ist fertig.", expected: .sentenceEnd),
        .init(name: "german quote", before: "Er sagte „fertig.“", expected: .sentenceEnd),
        .init(name: "ellipsis", before: "And then…", expected: .sentenceEnd),
        .init(name: "three dots", before: "And then...", expected: .sentenceEnd),
        .init(name: "year stop", before: "It ended in 2024.", expected: .sentenceEnd),
        .init(name: "emoji before stop", before: "Done 🎉.", expected: .sentenceEnd),
        .init(name: "next line exists", before: "Done.", after: "\nNext line", expected: .sentenceEnd),
        .init(name: "hebrew sentence", before: "סיימתי היום.", expected: .sentenceEnd),

        // Abbreviations and initials: never sentence end.
        .init(name: "Dr stop", before: "Dr.", expected: .none),
        .init(name: "Dr space", before: "Dr. ", expected: .none),
        .init(name: "e.g.", before: "Use fruit, e.g.", expected: .none),
        .init(name: "e.g. space", before: "Use fruit, e.g. ", expected: .none),
        .init(name: "i.e.", before: "It is ready, i.e.", expected: .none),
        .init(name: "etc", before: "Pens, paper, etc.", expected: .none),
        .init(name: "Mr", before: "Mr.", expected: .none),
        .init(name: "Mrs space", before: "Mrs. ", expected: .none),
        .init(name: "Prof", before: "Prof.", expected: .none),
        .init(name: "vs", before: "Cats vs.", expected: .none),
        .init(name: "initial", before: "J.", expected: .none),
        .init(name: "initials spaces", before: "J. R. R. ", expected: .none),
        .init(name: "a.m.", before: "At 9 a.m.", expected: .none),
        .init(name: "p.m. space", before: "At 9 p.m. ", expected: .none),
        .init(name: "U.S.", before: "In the U.S.", expected: .none),
        .init(name: "No.", before: "No. ", expected: .none),
        .init(name: "german z.b.", before: "Zum Beispiel, z. B.", expected: .none),
        .init(name: "german Dr", before: "Dr.", expected: .none),
        .init(name: "decimal not boundary today", before: "It cost 3.5 dollars today and ", expected: .midSentence),

        // Partway, spaced scripts.
        .init(name: "four words space", before: "one two three four ", expected: .midSentence),
        .init(name: "three words space", before: "one two three ", expected: .none),
        .init(name: "four words no space", before: "one two three four", expected: .none),
        .init(name: "after sentence restart", before: "First sentence here. Second sentence starts now and ", expected: .midSentence),
        .init(name: "after abbrev mid", before: "Dr. Smith went to the shop ", expected: .midSentence),
        .init(name: "german mid", before: "Ich habe heute morgen einen langen Brief geschrieben und ", expected: .midSentence),
        .init(name: "arabic mid", before: "ذهب الرجل إلى السوق لشراء الخبز اليوم ", expected: .midSentence),
        .init(name: "hebrew mid", before: "הלכתי היום לשוק לקנות לחם וחלב ", expected: .midSentence),
        .init(name: "hebrew short", before: "שלום עולם היום ", expected: .none),
        .init(name: "tab after words", before: "word word word word\t", expected: .midSentence),
        .init(name: "url words", before: "Visit example.com today please now ", expected: .midSentence),
        .init(name: "emoji words", before: "Emoji 🎉 works really well ", expected: .midSentence),
        .init(name: "emoji no space", before: "I love this 🎉🎉", expected: .none),
        .init(name: "inside word", before: "one two three fo", expected: .none),
        .init(name: "comma is not end", before: "one, two, three, four,", expected: .none),

        // Partway, scripts without spaces: twelve CJK characters.
        .init(name: "chinese long", before: "今天天气很好我们打算去公园散步然后回家休息一会儿", expected: .midSentence),
        .init(name: "chinese short", before: "今天天气很好", expected: .none),
        .init(name: "japanese long", before: "今日はとても良い天気なので公園を散歩しました", expected: .midSentence),
        .init(name: "japanese short", before: "良い天気です", expected: .none),
        .init(name: "chinese restart short", before: "结束了。今天天气很好我们去公园", expected: .none),
        .init(name: "chinese spaced words", before: "今天 我们 去 公园 散步 ", expected: .midSentence),
        .init(name: "hangul long", before: "오늘날씨가좋아서공원에서산책을했습니다", expected: .midSentence),
        .init(name: "hangul short", before: "오늘날씨가좋아요", expected: .none),
        .init(name: "cjk then sentence stop char", before: "我很好。", expected: .sentenceEnd),

        // Empty line.
        .init(name: "empty", before: "", expected: .emptyLine),
        .init(name: "spaces only", before: "   ", expected: .emptyLine),
        .init(name: "after newline", before: "Para one.\n", expected: .emptyLine),
        .init(name: "after blank line", before: "Para one.\n\n", expected: .emptyLine),
        .init(name: "empty line text below", before: "Para one.\n", after: "\nSecond para", expected: .emptyLine),

        // Never here.
        .init(name: "heading words", before: "# Title words here now ", expected: .none),
        .init(name: "heading stop", before: "## Heading.", expected: .none),
        .init(name: "heading hashes only", before: "### ", expected: .none),
        .init(name: "table row", before: "| a | b | ", expected: .none),
        .init(name: "table row tight", before: "|a|b|", expected: .none),
        .init(name: "text after cursor", before: "Done.", after: "More text", expected: .none),
        .init(name: "space text after", before: "Done. ", after: " more", expected: .none),
        .init(name: "fence line", before: "```swift", expected: .none),
        .init(name: "list marker", before: "1. ", expected: .none),
        .init(name: "list marker two digits", before: "12. ", expected: .none),
        .init(name: "dash line", before: "---", expected: .none),
        .init(name: "mid word after stop space one word", before: "Done. Nx", expected: .none),

        // Whole-note shape: front matter and code.
        .init(name: "in front matter", before: "---\ntitle: Done.\n", expected: .none,
              document: "---\ntitle: Done.\n"),
        .init(name: "after front matter", before: "---\ntitle: Hi\n---\nDone.", expected: .sentenceEnd,
              document: "---\ntitle: Hi\n---\nDone."),
        .init(name: "in fence", before: "Text.\n\n```\ncode words here now.", expected: .none,
              document: "Text.\n\n```\ncode words here now.\n```\n"),
        .init(name: "in tilde fence", before: "~~~\ninner text here.", expected: .none,
              document: "~~~\ninner text here.\n~~~\n"),
        .init(name: "after fence", before: "```\ncode\n```\nDone.", expected: .sentenceEnd,
              document: "```\ncode\n```\nDone."),
        .init(name: "indented code", before: "Para.\n\n    let x = 1.", expected: .none,
              document: "Para.\n\n    let x = 1.\n"),
        .init(name: "indented continuation", before: "Para.\n\n    code one.\n    code two.", expected: .none,
              document: "Para.\n\n    code one.\n    code two.\n"),
        .init(name: "wrapped line not code", before: "Para text\n    wrapped line here.", expected: .sentenceEnd,
              document: "Para text\n    wrapped line here.\n"),
    ]

    @Test func momentTable() {
        #expect(Self.cases.count >= 80, "moment table has \(Self.cases.count) cases, need at least 80")
        for c in Self.cases {
            let got: SuggestMoment
            if let document = c.document {
                let shape = SuggestNoteShape(document: document)
                let line = c.before.count { $0 == "\n" }
                got = SuggestRules.moment(before: c.before, after: c.after, shape: shape, cursorLine: line)
            } else {
                got = SuggestRules.moment(before: c.before, after: c.after)
            }
            #expect(got == c.expected, "\(c.name): before=\(c.before.debugDescription) after=\(c.after.debugDescription) got \(got) want \(c.expected)")
        }
    }

    @Test func documentConvenienceAgrees() {
        let document = "Intro done.\n\n```\ncode.\n```\nNext sentence here."
        let shape = SuggestNoteShape(document: document)
        // Cursor at the very end: sentence end.
        #expect(SuggestRules.moment(document: document, characterOffset: document.count, shape: shape) == .sentenceEnd)
        // Cursor after "code." inside the fence: none.
        let codeOffset = (document as NSString).range(of: "code.").location + 5
        // NSString location is UTF-16; this document is pure ASCII.
        #expect(SuggestRules.moment(document: document, characterOffset: codeOffset, shape: shape) == .none)
        // Cursor at the start of the empty-ish line after Intro.
        #expect(SuggestRules.moment(document: document, characterOffset: 12, shape: shape) == .emptyLine)
    }

    @Test func shapeLinesAndParagraphs() {
        let document = "One para.\n\nSecond para.\n\n```\ncode\n```\nThird."
        let shape = SuggestNoteShape(document: document)
        #expect(shape.lineCount == 8)
        #expect(shape.lineIndex(forCharacterOffset: 0) == 0)
        #expect(shape.isExcluded(line: 4))
        #expect(shape.isExcluded(line: 5))
        #expect(shape.isExcluded(line: 6))
        #expect(!shape.isExcluded(line: 7))
        #expect(shape.paragraphIndex(forLine: 0) == shape.paragraphIndex(forLine: 1))
        #expect(shape.paragraphIndex(forLine: 2) > shape.paragraphIndex(forLine: 0))
    }

    @Test func shapeHandlesUnclosedFenceToEnd() {
        let shape = SuggestNoteShape(document: "Text.\n\n```\nnever closed words here.")
        let last = shape.lineCount - 1
        #expect(shape.isExcluded(line: last))
    }
}
