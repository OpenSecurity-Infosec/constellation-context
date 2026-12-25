import ContextDomain
import Foundation
import Testing

@Suite struct JSONFormatTests {
    private func format(_ text: String, _ variant: JSONVariant = .strict) -> String? {
        try? JSONFormat.format(text, variant: variant)
    }

    @Test func layout() {
        #expect(format("{\"a\":1,\"b\":[1,2],\"c\":{},\"d\":[ ]}")
            == "{\n  \"a\": 1,\n  \"b\": [\n    1,\n    2\n  ],\n  \"c\": {},\n  \"d\": []\n}")
    }

    @Test func keepsWhatIsWritten() {
        let text = "[\n  1E+10,\n  0.500,\n  -0,\n  1e400,\n  \"\\u0041\\ud800\",\n  12345678901234567890123\n]"
        #expect(format(text) == text)
        #expect(format("{\"z\":1,\"a\":2,\"z\":3}") == "{\n  \"z\": 1,\n  \"a\": 2,\n  \"z\": 3\n}")
        #expect(format("\u{FEFF}[1]")?.utf16.first == 0xFEFF)
    }

    @Test func keepsLineEnds() {
        #expect(format("{\r\n\"a\": 1\r\n}\r\n") == "{\r\n  \"a\": 1\r\n}\r\n")
        #expect(format("[1]\n") == "[\n  1\n]\n")
        #expect(format("[\r1]") == "[\r  1\r]")
    }

    @Test(arguments: [
        "{\n  \"a\": 1, // about a\n  \"b\": 2 // about b\n}",
        "{\n  \"a\": 1,\n  // about b\n  \"b\": 2\n  // the end\n}\n",
        "// head\n\n{ // open\n  \"a\": /* one */ 1\n}\n// tail\n",
        "[\n  /* one */ 1,\n  2 /* two */,\n  [ /* none */ ]\n]",
        "{\n  \"a\": 1,\n\n  // a new part\n\n  \"b\": 2\n}",
        "[\n  1, /* a\n long one */\n  2,\n]",
    ])
    func commentsStayWhereTheyAre(_ text: String) {
        #expect(format(text, .withComments) == text)
    }

    @Test func commentsKeepTheirCompany() {
        #expect(format("{/* a */\"a\":1/* one */}", .withComments) == "{\n  /* a */ \"a\": 1 /* one */\n}")
        #expect(format("[1 // one\n,2]", .withComments) == "[\n  1 // one\n  ,\n  2\n]")
    }

    @Test func refusesWithASentence() {
        func refusal(_ text: String, _ variant: JSONVariant = .strict) -> String? {
            do throws(JSONFormat.Refusal) { _ = try JSONFormat.format(text, variant: variant); return nil } catch { return error.message }
        }
        #expect(refusal("[1,") == "The [ on line 1 is never closed.")
        #expect(refusal("[1, /* which? */ 2]", .withComments)
            == "The comment on line 1 could belong to what is before it or after it. Give it its own line first.")
        #expect(refusal(String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000))
            == "This JSON is nested too deeply to format.")
    }

    @Test func jsonLines() {
        #expect(format("{\"a\": 1}\r\n[1, 2]\r\n\r\n \"x y\" ", .lines) == "{\"a\":1}\r\n[1,2]\r\n\r\n\"x y\"")
        #expect(format("{\"a\": 1}\n", .lines) == "{\"a\":1}\n")
    }

    /// Comments and breaks thrown in anywhere: only white space changes, and
    /// a second Format changes nothing.
    @Test func changesOnlyWhiteSpace() {
        var random = SeededRandom(state: 0xC17E_2027)
        let parts = ["{", "\"a b\"", ":", "[", "1.0", ",", "{", "}", ",", "\"\\\" //\"", "]", ",", "\"c\"", ":", "null", "}"]
        let gaps = ["", "", " ", "\n", "\n\n", "/* x  y */", " // z\n", "\n// w\n", "\n/* v\n u */ "]
        var formatted = 0
        for _ in 0..<5000 {
            let text = parts.map { $0 + (gaps.randomElement(using: &random) ?? "") }.joined()
            guard let once = format(text, .withComments) else { continue }
            formatted += 1
            #expect(once.filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace })
            #expect(format(once, .withComments) == once, "\(text.debugDescription)")
        }
        #expect(formatted > 1000)
    }

    @Test func takesEvenTime() {
        #expect(growsEvenly(1500) { _ = format(String(repeating: "{\"a\": 1}\n", count: $0), .lines) })
        #expect(growsEvenly(1500) { _ = format("[" + String(repeating: "{\"a\": [1]},", count: $0) + "1]") })
        #expect(growsEvenly(1500) { _ = format(String(repeating: "[", count: $0) + String(repeating: "]", count: $0)) })
    }
}
