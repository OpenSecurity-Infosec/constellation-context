import ContextDomain
import Foundation
import Testing

@Suite struct JSONCheckTests {
    func error(_ text: String, variant: JSONVariant = .strict) -> CodeProblem? {
        JSONCheck.check(text, variant: variant).firstError
    }

    @Test func validTexts() {
        for text in ["{}", "[]", "{\"a\": [1, 2.5e3, true, null]}", "\"str\"", "42", "true",
                     "\u{FEFF}{\"bom\": true}", "{\"dup\": 1}"] {
            #expect(JSONCheck.check(text).isValid, "\(text)")
        }
    }

    @Test func missingCommaIsOnTheLineWhereItBelongs() {
        let text = "{\n  \"a\": 1\n  \"b\": 2\n}"
        let problem = error(text)
        #expect(problem?.message == "A comma is missing after line 2.")
        #expect(problem?.line == 2)
        #expect(problem?.column == 9)
    }

    @Test func missingCommaInArray() {
        let problem = error("[1\n2]")
        #expect(problem?.message == "A comma is missing after line 1.")
        #expect(problem?.line == 1)
    }

    @Test func missingColon() {
        let problem = error("{\"a\"\n1}")
        #expect(problem?.message.hasPrefix("A colon is missing after line 1.") == true)
        #expect(problem?.line == 1)
    }

    @Test func trailingCommaStrictButNotJSONC() {
        #expect(error("{\"a\": 1,}")?.message.contains("trailing comma") == true)
        #expect(error("[1, 2,]", variant: .jsonc) == nil)
    }

    @Test func commentsStrictButNotJSONC() {
        #expect(error("// c\n{}") != nil)
        #expect(error("/* c */ {}", variant: .jsonc) == nil)
        #expect(error("{ /* c */ \"a\": 1 }", variant: .jsonc) == nil)
        #expect(error("/* never closed", variant: .jsonc)?.message.contains("comment") == true)
    }

    @Test func singleQuotesBadEscapesAndControls() {
        #expect(error("{'a': 1}")?.message.contains("Single quotes") == true)
        #expect(error("\"bad \\q escape\"")?.message.contains("escape") == true)
        #expect(error("\"bad \\u12G4\"")?.message.contains("escape") == true)
        #expect(error("\"a\u{0001}b\"")?.message.contains("control") == true)
    }

    @Test func unclosedStringAndBrackets() {
        #expect(error("\"abc")?.message == "This text is not closed.")
        #expect(error("{\"a\": \"abc\n}")?.message == "This text is not closed.")
        #expect(error("{\"a\": 1")?.message.contains("not closed") == true)
        #expect(error("[1, [2, 3]")?.message.contains("not closed") == true)
        #expect(error("{\"a\": [1}]")?.message.contains("does not match") == true)
    }

    @Test func duplicateKeyWarnsButStaysValid() {
        let result = JSONCheck.check("{\"a\": 1, \"a\": 2, \"b\": {\"a\": 3, \"a\": 4}}")
        #expect(result.isValid)
        #expect(result.warnings.count == 2)
        #expect(result.warnings.allSatisfy { $0.severity == .warning })
    }

    @Test func wrongNumbers() {
        for text in ["01", "1.", ".5", "+1", "1e", "-", "1e+", "0x10"] {
            #expect(error(text) != nil, "\(text)")
        }
        #expect(error("1e400")?.message.contains("too large") == true)
        #expect(error("-0.5e-3") == nil)
    }

    @Test func textAfterEndAndEmpty() {
        #expect(error("{} garbage")?.message.contains("after the end") == true)
        #expect(error("") != nil)
        #expect(error("   \n ") != nil)
    }

    @Test func loneSurrogatesRejectedPairsAccepted() {
        #expect(error("\"\\ud800\"")?.message.contains("whole character") == true)
        #expect(error("\"\\udc00\"")?.message.contains("whole character") == true)
        #expect(error("\"\\ud800\\u0041\"")?.message.contains("whole character") == true)
        #expect(error("\"\\ud83d\\ude00\"") == nil)
    }

    @Test func hundredThousandDeepDoesNotOverflow() {
        let text = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
        #expect(JSONCheck.check(text).isValid)
        let unclosed = String(repeating: "[", count: 100_000)
        #expect(JSONCheck.check(unclosed).firstError != nil)
    }

    @Test func jsonLinesCheckedPerLine() {
        let ok = "{\"a\": 1}\n[1, 2]\n\n\"three\"\n"
        #expect(JSONCheck.check(ok, variant: .jsonLines).isValid)
        let bad = "{\"a\": 1}\n[1, 2]\n{\"b\": }\n{\"c\": 3}"
        let problem = JSONCheck.check(bad, variant: .jsonLines).firstError
        #expect(problem?.line == 3)
    }

    @Test func firstErrorOnly() {
        let result = JSONCheck.check("{bad, also bad}")
        #expect(result.firstError != nil)
        #expect(result.problems.count == 1)
    }

    @Test func agreesWithJSONSerializationOnFiftyThousand() {
        // Seed 0xC17E_2026_1225_0002: mutate valid seeds and generate
        // random short texts; compare against Foundation with
        // .allowFragments. Deliberate differences (documented on
        // JSONCheck): trailing commas and overflowing negative numbers.
        let seed: UInt64 = 0xC17E_2026_1225_0002
        var state = seed
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        func below(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
        let seeds = [
            "{\"name\": \"example\", \"values\": [1, 2.5, -3e2, true, false, null]}",
            "[{\"a\": {\"b\": [[]]}}, \"text\", 42]",
            "{\"esc\": \"a\\nb\\u0041\", \"empty\": {}, \"arr\": []}",
            "\"a lone string\"", "-17.25e+4", "[[[[[[[[[[1]]]]]]]]]]",
        ]
        let alphabet = Array("{}[]\",:0123456789truefalsn.eE+-\\ \n").map { String($0) }
        var deliberate = 0
        for iteration in 0..<50_000 {
            var units = Array(seeds[below(seeds.count)].utf16)
            let mutations = below(4)
            for _ in 0..<mutations {
                let op = below(3)
                if units.isEmpty { break }
                let at = below(units.count + 1)
                switch op {
                case 0:
                    if at < units.count { units.remove(at: at) }
                case 1:
                    let ch = alphabet[below(alphabet.count)]
                    units.insert(contentsOf: ch.utf16, at: at)
                default:
                    if at < units.count {
                        let ch = alphabet[below(alphabet.count)]
                        units.replaceSubrange(at..<(at + 1), with: ch.utf16)
                    }
                }
            }
            if iteration % 5 == 0 { units = Array(seeds[below(seeds.count)].utf16) }
            let text = String(decoding: units, as: UTF16.self)
            let ours = JSONCheck.check(text)
            let foundationOK = (try? JSONSerialization.jsonObject(
                with: Data(text.utf8), options: [.allowFragments])) != nil
            if ours.isValid != foundationOK {
                let message = ours.firstError?.message ?? ""
                let isDeliberate = message.contains("trailing comma") || message.contains("too large")
                #expect(isDeliberate, "seed \(seed) iteration \(iteration): \(text.debugDescription)")
                if isDeliberate { deliberate += 1 }
            }
        }
        #expect(deliberate >= 0) // counted, not asserted: deliberate differences are allowed
    }
}
