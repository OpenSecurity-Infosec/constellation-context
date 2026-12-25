@testable import ContextAI
import Foundation
import Testing

@Suite struct SuggestCleanerTests {
    @Test func dropsRepeatsGreetingsQuotesEmptyAndBlackedOut() {
        #expect(SuggestCleaner.cleaned(reply: "   ", before: "Done.", maxLengthCharacters: 100) == nil)
        #expect(SuggestCleaner.cleaned(reply: "Hello there friend", before: "Done.", maxLengthCharacters: 100) == nil)
        #expect(SuggestCleaner.cleaned(reply: "Good morning. Today", before: "Done.", maxLengthCharacters: 100) == nil)
        #expect(SuggestCleaner.cleaned(reply: "“A quote opens", before: "Done.", maxLengthCharacters: 100) == nil)
        #expect(SuggestCleaner.cleaned(reply: "the words ▮ here", before: "Done.", maxLengthCharacters: 100) == nil)
        #expect(SuggestCleaner.cleaned(reply: "This was Blacked Out by redaction", before: "Done.", maxLengthCharacters: 100) == nil)
        #expect(SuggestCleaner.cleaned(
            reply: "one two three four five six seven",
            before: "We counted one two three four five",
            maxLengthCharacters: 200) == nil)
    }

    @Test func keepsGoodSentenceStartsAndOpenQuotes() {
        // "Good ideas" is the writer's sentence, not a greeting.
        #expect(SuggestCleaner.cleaned(reply: "Good ideas win", before: "Done.", maxLengthCharacters: 100) == " Good ideas win")
        // A quote the writer already opened may be continued.
        #expect(SuggestCleaner.cleaned(reply: "“and then we left", before: "She said “", maxLengthCharacters: 100) == "“and then we left")
    }

    @Test func cutsAtWordBoundaryAndNeverSplitsEmoji() {
        let cut = SuggestCleaner.cleaned(
            reply: "alpha beta gamma delta epsilon", before: "Done.",
            maxLengthCharacters: 12)
        #expect(cut == " alpha beta")
        // CJK with no spaces: hard character cut, grapheme-safe.
        let cjk = SuggestCleaner.cleaned(
            reply: "今天天气很好我们去公园散步回家休息",
            before: "他说", maxLengthCharacters: 5)
        #expect(cjk == "今天天气很")
        // Emoji are grapheme clusters: cutting by characters is safe.
        let emoji = SuggestCleaner.cleaned(
            reply: "👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦 next words here",
            before: "Done.", maxLengthCharacters: 4)
        #expect(emoji.map { $0.count <= 5 } == true) // leading joining space + at most 4
        #expect(emoji?.contains("👨‍👩‍👧‍👦") == true)
    }

    @Test func joiningSpaces() {
        // Sentence end gets one space.
        #expect(SuggestCleaner.cleaned(reply: "Next words", before: "Done.", maxLengthCharacters: 100) == " Next words")
        // Already a trailing space before the cursor: none added.
        #expect(SuggestCleaner.cleaned(reply: "next words", before: "one two three four ", maxLengthCharacters: 100) == "next words")
        // No space before punctuation.
        #expect(SuggestCleaner.cleaned(reply: ", and then", before: "one two three four", maxLengthCharacters: 100) == ", and then")
        // No space between CJK characters.
        #expect(SuggestCleaner.cleaned(reply: "我们回家", before: "今天很晚了", maxLengthCharacters: 100) == "我们回家")
        // CJK full stop also takes no leading space.
        #expect(SuggestCleaner.cleaned(reply: "。然后", before: "今天结束了", maxLengthCharacters: 100) == "。然后")
        // Start of a line: no space.
        #expect(SuggestCleaner.cleaned(reply: "New para words", before: "Done.\n", maxLengthCharacters: 100) == "New para words")
        // Arabic words join with a space like any other words.
        #expect(SuggestCleaner.cleaned(reply: "ثم عدنا", before: "ذهبنا.", maxLengthCharacters: 100) == " ثم عدنا")
    }

    @Test func injectedBlackoutCheckIsAsked() {
        let cleaned = SuggestCleaner.cleaned(
            reply: "secret plans for Tuesday", before: "Done.", maxLengthCharacters: 100,
            blackoutCheck: { $0.contains("secret") })
        #expect(cleaned == nil)
    }
}

@Suite struct SuggestRequestTests {
    static let parts = SuggestParts(
        told: "Write plainly.",
        voice: "Short sentences.",
        skills: "Skill: reports.",
        samples: "Sample passage here.",
        facts: "Fact: met on Tuesday."
    )

    @Test func stablePrefixIsByteIdentical() {
        let a = SuggestRequest(parts: Self.parts, pageBeforeCursor: "First page ending.")
        let b = SuggestRequest(parts: Self.parts, pageBeforeCursor: "A different page ending now.")
        #expect(a.systemText == b.systemText)
        #expect(Data(a.systemText.utf8) == Data(b.systemText.utf8))
        #expect(a.userText != b.userText)
    }

    @Test func orderAndBuiltInText() {
        let request = SuggestRequest(parts: Self.parts, pageBeforeCursor: "Page.")
        let system = request.systemText
        #expect(system.hasPrefix(SuggestRequest.builtInText))
        let markers = ["What it's told", "How I write", "Skills", "Pages like it", "Facts"]
        var last: String.Index? = nil
        for marker in markers {
            let range = system.range(of: marker)
            #expect(range != nil, "missing \(marker)")
            if let last, let range {
                #expect(range.lowerBound > last, "\(marker) out of order")
            }
            last = range?.lowerBound
        }
        #expect(system.contains("Continue the page in the writer's own voice."))
        #expect(system.contains("Reply with only the words that come next, starting exactly at the cursor."))
        #expect(request.userText == "Page.")
    }

    @Test func emptyPartsAreOmittedDeterministically() {
        let bare = SuggestRequest(parts: .empty, pageBeforeCursor: "Page.")
        #expect(bare.systemText == SuggestRequest.builtInText)
    }

    @Test func pageCutAtParagraphBoundary() {
        let page = String(repeating: "Old paragraph text here.\n\n", count: 20) + "The current paragraph ends here."
        let request = SuggestRequest(parts: .empty, pageBeforeCursor: page, pageCharacterLimit: 120)
        #expect(request.userText.hasPrefix("Old paragraph text here.\n\n") || request.userText.hasPrefix("The current"))
        #expect(request.userText.count <= 120)
        #expect(request.userText.hasSuffix("The current paragraph ends here."))
    }

    @Test func pageCutHardWhenNoBoundary() {
        let page = String(repeating: "字", count: 500)
        let request = SuggestRequest(parts: .empty, pageBeforeCursor: page, pageCharacterLimit: 50)
        #expect(request.userText.count == 50)
    }
}
