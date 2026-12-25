import ContextDomain
import Foundation
import Testing

@Suite struct JSONCheckTests {
    /// The text, the line of the error, and its sentence.
    @Test(arguments: [
        ("{\n  \"a\": 1\n  \"b\": 2\n}", 2, "A comma is missing after line 2."),
        ("[1\n2]", 1, "A comma is missing after line 1."),
        ("{\"a\"\n1}", 1, "A colon is missing after this key."),
        ("{\"a\": 1,}", 1, "Nothing comes after this comma. Remove it."),
        ("[1,\n]", 1, "Nothing comes after this comma. Remove it."),
        ("[1,,2]", 1, "There is nothing between these two commas."),
        ("[,1]", 1, "There is nothing before this comma."),
        ("{\"a\": [1, 2\n  \"b\": 3}", 2, "This key comes before the [ on line 1 is closed."),
        ("{\"a\": [1, 2}", 1, "This } comes before the [ on line 1 is closed."),
        ("{\"a\":\n4,\n5]", 3, "Inside { }, each value needs a key in double quotes before it."),
        ("{\"a\": 1 2}", 1, "Only a comma or } can follow the value before this."),
        ("{\"a\": \n}", 1, "This key has no value."),
        ("{\"a\", 1}", 1, "This key has no value."),
        ("{\n\"a\": 1", 1, "The { on line 1 is never closed."),
        ("[\n[1]", 1, "The [ on line 1 is never closed."),
        ("{}\n}", 2, "This } closes nothing."),
        ("{}\n{}", 2, "The JSON value ended on line 1. Nothing can follow it."),
        ("", 1, "There is no JSON value here yet."),
        ("[True]", 1, "JSON writes this as true."),
        ("[None]", 1, "JSON writes this as null."),
        ("[NaN]", 1, "JSON has no such value."),
        ("[abc]", 1, "Text needs double quotes at both ends."),
        ("['a']", 1, "JSON uses double quotes, not single quotes."),
        ("[\"a\n\"]", 1, "This text is not closed on its line."),
        ("[\"a\\q\"]", 1, "JSON does not have this escape."),
        ("[\"\\u12G4\"]", 1, "\\u needs four hexadecimal digits after it."),
        ("[\"a\u{1}\"]", 1, "A control character inside text must be written as an escape."),
        ("[01]", 1, "A number cannot start with an extra zero."),
        ("[1.]", 1, "A number needs a digit after the point."),
        ("[.5]", 1, "A number needs a digit before the point."),
        ("[1e+]", 1, "A number needs a digit after the e."),
        ("[+1]", 1, "A number cannot start with a plus sign."),
        ("[0x10]", 1, "This is not a number JSON knows."),
        ("[1] // a", 1, "This kind of JSON file has no comments."),
        ("[😀]", 1, "This character does not belong in JSON."),
    ])
    func saysWhatIsWrong(_ text: String, _ line: Int, _ message: String) {
        let error = JSONCheck(text).error
        #expect(error?.message == message)
        #expect(error?.line == line)
        #expect((error?.range.upperBound ?? 0) <= text.utf16.count)
    }

    @Test(arguments: ["{}", "42", "\"a\"", "\u{FEFF}[true, null]", "[-0.5e-3, 1E+2, -0]", "[\"\\ud83d\\ude00\"]", "[\"\u{7F}\"]"])
    func validWithoutWarnings(_ text: String) {
        let check = JSONCheck(text)
        #expect(check.error == nil && check.warnings.isEmpty)
    }

    @Test func warnsButAccepts() {
        for text in ["[1e400]", "[-1e400]", "[\"\\ud800\"]", "[\"\\udc00\\ud800a\"]", "{\"a\": 1, \"\\u0061\": 2}"] {
            let check = JSONCheck(text)
            #expect(check.error == nil && !check.warnings.isEmpty, "\(text)")
        }
        #expect(JSONCheck("{\"a\": {\"b\": 1, \"b\": 2}, \"a\": 3, \"b\": 4}").warnings.count == 2)
        // The same letter written in two ways is two keys.
        #expect(JSONCheck("{\"\u{E9}\": 1, \"e\u{301}\": 2}").warnings.isEmpty)
    }

    @Test func commentsAndTrailingCommas() {
        for text in ["/* a */ [1, 2,] // b", "{\"a\": 1,}", "// a\n{}"] {
            #expect(JSONCheck(text, variant: .withComments).error == nil)
            #expect(JSONCheck(text).error != nil)
        }
        #expect(JSONCheck("[,]", variant: .withComments).error != nil)
        #expect(JSONCheck("[1] /* a", variant: .withComments).error?.message == "This comment is not closed.")
    }

    @Test func eachLineOfJSONLines() {
        #expect(JSONCheck("{\"a\": 1}\r\n[1, 2]\r\n\r\n\"three\"\r\n", variant: .lines).error == nil)
        let error = JSONCheck("{\"a\": 1}\n[1, 2]\n{\"b\": 1 \"c\": 2}\n", variant: .lines).error
        #expect(error?.line == 3)
        #expect(error?.message == "A comma is missing after line 3.")
        #expect(JSONCheck("[1,\n2]", variant: .lines).error?.line == 1)
    }

    @Test func variantsByName() {
        #expect(JSONVariant(fileName: "a.json") == .strict)
        #expect(["a.jsonc", "tsconfig.json", "tsconfig.base.json", "jsconfig.json"].allSatisfy { JSONVariant(fileName: $0) == .withComments })
        #expect(["a.jsonl", "A.NDJSON"].allSatisfy { JSONVariant(fileName: $0) == .lines })
    }

    @Test func depthAndSizeTakeEvenTime() {
        #expect(JSONCheck(String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)).error == nil)
        #expect(growsEvenly(3000) { _ = JSONCheck(String(repeating: "{\"a\":", count: $0)) })
        #expect(growsEvenly(1500) { count in
            _ = JSONCheck("{" + (0..<count).map { "\"k\($0)\": 1" }.joined(separator: ",") + "}")
        })
    }

    /// Foundation also takes trailing commas and refuses the two things that
    /// are only warnings here.
    @Test func agreesWithFoundation() {
        var random = SeededRandom(state: 0xC17E_2026)
        let seeds = [
            "{\"name\": \"example\", \"values\": [1, 2.5, -3e2, true, false, null]}",
            "[{\"a\": {\"b\": [[]]}}, \"text\", 42]", "{\"esc\": \"a\\nb\\u0041\", \"empty\": {}}", "-17.25e+4",
        ].map { Array($0) }
        let alphabet = Array("{}[]\",:0123456789truefalsn.eE+-\\ \n")
        for _ in 0..<20_000 {
            var text = seeds.randomElement(using: &random) ?? []
            for _ in 0..<Int.random(in: 0..<4, using: &random) {
                let place = Int.random(in: 0...text.count, using: &random)
                let end = min(text.count, place + Int.random(in: 0...1, using: &random))
                text.replaceSubrange(place..<end, with: Bool.random(using: &random) ? [alphabet.randomElement(using: &random) ?? " "] : [])
            }
            let check = JSONCheck(String(text))
            let isValid = (try? JSONSerialization.jsonObject(with: Data(String(text).utf8), options: .fragmentsAllowed)) != nil
            if check.error == nil, !check.warnings.isEmpty { continue }
            if check.error?.message == "Nothing comes after this comma. Remove it." { continue }
            #expect((check.error == nil) == isValid, "\(String(text))")
        }
    }
}
