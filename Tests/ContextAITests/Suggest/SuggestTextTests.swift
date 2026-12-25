@testable import ContextAI
import Foundation
import Testing

@Suite struct SuggestTextTests {
    @Test func moments() {
        let cases: [(String, SuggestMoment)] = [
            ("Done.", .sentenceEnd), ("Done. ", .sentenceEnd), ("She said \"go.\"", .sentenceEnd), ("(It worked.)", .sentenceEnd),
            ("Er sagte „fertig.“", .sentenceEnd), ("今天结束了。", .sentenceEnd), ("すごい！", .sentenceEnd), ("كيف حالك؟", .sentenceEnd),
            ("یہ مکمل ہو گیا۔", .sentenceEnd), ("यह पूरा हो गया।", .sentenceEnd), ("And then...", .sentenceEnd), ("Done 🎉.", .sentenceEnd),
            ("It ended in 2024.", .sentenceEnd), ("The answer is no.", .sentenceEnd), ("We met in the sun and sat.", .sentenceEnd),
            ("- [x] Bread is done.", .sentenceEnd), ("> Quoted text ends.", .sentenceEnd), ("See https://a.example/b. ", .sentenceEnd),
            ("Dr.", .none), ("Use fruit, e.g. ", .none), ("J. R. ", .none), ("Zum Beispiel, z. B.", .none), ("No. ", .none), ("Pens, etc.", .none),
            ("Am 3.", .none), ("1. ", .none), ("  3. ", .none), ("3.", .none), ("- ", .none), ("- [ ] ", .none), ("> ", .none), ("See https://a.example/b?", .none),
            ("one two three four ", .midSentence), ("one two three ", .none), ("one two three four", .none), ("one, two, three, four,", .none),
            ("First one is here. Second sentence now ", .none), ("Dr. Smith went to the shop ", .midSentence), ("It cost 3.5 dollars and ", .midSentence),
            ("הלכתי היום לשוק לקנות לחם ", .midSentence), ("- [ ] buy milk ", .none), ("> a b c ", .none), ("1. a b c ", .none), ("- one two three four ", .midSentence),
            ("今天天气很好我们打算去公园散步", .midSentence), ("今天天气很好我们打算去公园散步，", .midSentence), ("今天天气很好", .none), ("结束了。今天天气很好我们去公园", .none),
            ("今日はとても良い天気なので公園を", .midSentence), ("저는 오늘 아침에 회사에서 회의를 하", .none), ("저는 오늘 아침에 회사에서 ", .midSentence),
            ("", .emptyLine), ("Text.\n", .emptyLine), ("  ", .emptyLine),
            ("# Title words here now ", .none), ("## Heading.", .none), ("###", .none), ("| a b c d ", .none), ("Name | what they do all day ", .none),
            ("Use `foo bar baz qux ", .none), ("See [[Some long note name ", .none), ("#tag one two three ", .midSentence),
            ("---\ntitle: It is done.", .none), ("---\na: b\n---\nIt is done.", .sentenceEnd), ("---\na: b\n---", .none),
            ("```\nIt is done.", .none), ("```\nx\n```\nIt is done.", .sentenceEnd), ("```\nx\n```", .none), ("~~~\n```\nIt is done.", .none),
            ("``\nIt is done.", .sentenceEnd), ("> ```\n> It is done.", .none), ("> ```\n> x\n\nIt is done.", .sentenceEnd), ("- ```\n  It is done.", .none),
            ("Text\r\n```\r\nIt is done.", .none), ("One.\r\nIt is done.", .sentenceEnd), ("# T\r\nIt is done.", .sentenceEnd), ("A\u{2028}b\n```\nIt is done.", .none),
            ("Text\n\n    It is done.", .none), ("Text\n    it is done.", .sentenceEnd), ("Text\n\n\tone.\n\n\tIt is done.", .none), ("- a\n    - It is done.", .sentenceEnd),
            ("In the U.S.A. ", .none), ("It is done.\u{A0}", .sentenceEnd), ("un\u{A0}deux\u{202F}trois quatre\u{A0}", .midSentence), ("\u{A0}", .emptyLine),
            ("---\r\na: b\r\n---\r\n\tIt is done.", .none), ("Text\r```\rIt is done.", .none), ("```\r\nx\r\n```\r\nIt is done.", .sentenceEnd), ("```\nx\n```", .none),
            ("a | b\n--- | ---\nAnna writes all the words ", .none), ("a | b\n--- | ---\nc | d\n\nIt is done.", .sentenceEnd),
        ]
        for (text, want) in cases { let got = SuggestMoment.at(endOf: text); #expect(got == want, "\(text.debugDescription): \(got), not \(want)") }
    }

    @Test func offers() {
        let cases: [(String, String, String?)] = [
            ("She said \"go.\"", "Then we left", " Then we left"), ("Er sagte „fertig.“", "Dann gingen wir", " Dann gingen wir"),
            ("Er sagte „", "fertig", "fertig"), ("She said \"", "go", "go"), ("She said “go", "”, then left", "”, then left"), ("She said “", "“go now", "go now"),
            ("Done.", "“A quote", nil), ("Done.", "Next", " Next"), ("one two ", " three", "three"), ("Done.\n", "Next", "Next"), ("one", ", two", ", two"),
            ("今天结束了。", "我们回家", "我们回家"), ("今日は終わりました。", " 明日また来ます", "明日また来ます"), ("我们去公园", "，然后回家", "，然后回家"),
            ("我们用", " Swift 写", " Swift 写"), ("我们用", "Swift 写", "Swift 写"), ("끝났습니다.", "내일 봅시다", " 내일 봅시다"), ("끝났습니다。", "内", "内"),
            ("Il est arrivé hier avec sa sœur", "! Quelle joie", " ! Quelle joie"), ("He came yesterday with his sister", "! What joy", "! What joy"),
            ("Il a dit hier à sa sœur «", "Bonjour", " Bonjour"), ("Il parle de l’", "homme", "homme"), ("a well-", "known", "known"),
            ("She held her ", "dear friend close", "dear friend close"), ("Done.", "Dear friend,", nil), ("Done.", "Good morning. Today", nil), ("Done.", "Good ideas win", " Good ideas win"),
            ("On Monday we went to the ", "went to the shop early", "shop early"), ("on Monday we went to the", "to the shop", " shop"), ("We count one two three four five", "one two three four five six", nil),
            ("our st", "strategy works", "rategy works"), ("our s", "strategy", "trategy"), ("our st", "and more", " and more"), ("I don't", "try it", " try it"),
            ("a well-kn", "known name", "own name"), ("我去公", "公园散步回来", "园散步回来"), ("James'", "new car", " new car"), ("James’", "new car", " new car"), ("Je pense qu'", "il vient", "il vient"),
            ("Quelle joie\u{A0}", "! Oui", "! Oui"), ("Il dit «\u{A0}", "« Bonjour", "Bonjour"),
            ("our strat", "strategy works", "egy works"), ("It is Done.", "Done and dusted", " Done and dusted"), ("他说今天天气", "今天天气很好", "很好"),
            ("Done.", "```\nthe next\n```", nil), ("Done.", "# Heading", nil), ("Done.", "- a", nil), ("Done.", "2. b", nil), ("Done.", "One line.\n\n# H", " One line."), ("Done.", "One\r\ntwo", " One"),
            ("Done.", "", nil), ("Done.", " \n ", nil), ("Done 🎉", "👨‍👩‍👧‍👦 came", " 👨‍👩‍👧‍👦 came"), ("ذهبنا.", "ثم عدنا", " ثم عدنا"),
        ]
        for (before, reply, want) in cases {
            let got = SuggestText.offer(from: reply, before: before, limit: 120)
            #expect(got == want, "\(before.debugDescription) + \(reply.debugDescription): \(got.debugDescription)")
        }
    }
    @Test func firstWords() {
        for (text, word) in [("我们去公园散步。", "我们"), ("散步。我们", "散步。"), (" don't go", " don't"), ("…", "…"), (" well-known name", " well-known"),
                             ("https://example.com/path is", "https://example.com/path"), ("🎉 next", "🎉"), (" Yes, it", " Yes,"), ("Swift我们", "Swift"), ("un\u{A0}deux", "un")] {
            #expect(SuggestText.firstWord(of: text) == word)
        }
    }
    @Test func aFenceFarAboveCounts() {
        let long = String(repeating: "Plain words are here.\n", count: 1000)
        #expect(SuggestMoment.at(endOf: "```\n" + long + "It is done.") == .none)
        #expect(SuggestMoment.at(endOf: "```\n" + long + "```\n" + long + "It is done.") == .sentenceEnd)
        #expect(SuggestMoment.at(endOf: "---\n" + long + "It is done.") == .none)
    }
    @Test func cutting() {
        #expect(SuggestText.offer(from: "alpha beta gamma", before: "", limit: 12) == "alpha beta")
        #expect(SuggestText.offer(from: "alpha beta gamma", before: "", limit: 10) == "alpha beta")
        #expect(SuggestText.offer(from: "abcdefghijkl", before: "", limit: 5) == nil)
        let zh = "你好 " + String(repeating: "天气很好我们去公园散步", count: 20), cut = SuggestText.offer(from: zh, before: "", limit: 120) ?? ""
        #expect((110...120).contains(cut.count)); #expect(!cut.hasSuffix("公"))
    }
}
