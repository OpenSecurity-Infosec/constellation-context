import ContextDomain
import Foundation
import Testing

@Suite struct JSONFormatTests {
    @Test func formatsWithTwoSpaceIndent() {
        let text = "{\"a\":1,\"b\":[1,2],\"c\":{}}"
        #expect(JSONFormat.format(text) == "{\n  \"a\": 1,\n  \"b\": [\n    1,\n    2\n  ],\n  \"c\": {}\n}")
    }

    @Test func preservesOrderNumbersEscapesAndDuplicates() {
        let text = "{\"z\":1e10,\"a\":007,\"z\":\"\\u0041\\n\"}"
        // 007 is not strict JSON, so use a valid twin for the number check.
        #expect(JSONFormat.format(text) == nil)
        let valid = "{\"z\":1E+10,\"a\":0.500,\"z\":\"\\u0041\\n\",\"m\":123456789012345678901234567890}"
        let formatted = JSONFormat.format(valid)
        #expect(formatted?.contains("\"z\": 1E+10") == true)
        #expect(formatted?.contains("\"a\": 0.500") == true)
        #expect(formatted?.contains("\"\\u0041\\n\"") == true)
        #expect(formatted?.contains("123456789012345678901234567890") == true)
        // Key order z, a, z, m, one key per line.
        if let formatted {
            let lines = formatted.components(separatedBy: "\n")
            #expect(lines.count >= 5)
            if lines.count >= 5 {
                #expect(lines[1].contains("\"z\""))
                #expect(lines[2].contains("\"a\""))
                #expect(lines[3].contains("\"z\""))
                #expect(lines[4].contains("\"m\""))
            }
        }
    }

    @Test func formattingThenParsingGivesSameValue() {
        let samples = [
            "{\"a\": [1, 2.5, {\"b\": \"c\"}], \"d\": null}",
            "[true, false, \"x\\u00e9\", -0.25e2]",
            "{\"dup\": 1, \"dup\": 2}",
            "\"scalar\"", "[]", "{}",
        ]
        for text in samples {
            guard let formatted = JSONFormat.format(text) else {
                #expect(Bool(false), "format refused \(text)")
                continue
            }
            let before = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.allowFragments])
            let after = try? JSONSerialization.jsonObject(with: Data(formatted.utf8), options: [.allowFragments])
            #expect((before as? NSObject) == (after as? NSObject), "\(text)")
            #expect(JSONFormat.format(formatted) == formatted, "not idempotent: \(text)")
        }
    }

    @Test func refusesErrors() {
        #expect(JSONFormat.format("{\"a\": }") == nil)
        #expect(JSONFormat.format("[1,") == nil)
        #expect(JSONFormat.format("") == nil)
    }

    @Test func jsoncKeepsCommentsAndTrailingComma() {
        let text = "// head\n{\"a\": 1, /* mid */ \"b\": [1, 2,],}"
        let formatted = JSONFormat.format(text, variant: .jsonc)
        #expect(formatted?.contains("// head") == true)
        #expect(formatted?.contains("/* mid */") == true)
        #expect(formatted?.contains("[") == true)
        if let formatted {
            #expect(JSONFormat.format(formatted, variant: .jsonc) == formatted)
            #expect(JSONCheck.check(formatted, variant: .jsonc).isValid)
        }
    }

    @Test func jsonLinesFormatEachLine() {
        let text = "{\"a\":1}\n[1,2,3]\n\n\"x\""
        let formatted = JSONFormat.format(text, variant: .jsonLines)
        #expect(formatted?.contains("\"a\":1") == true)
        #expect(formatted?.hasSuffix("\"x\"") == true)
        if let formatted {
            #expect(JSONFormat.format(formatted, variant: .jsonLines) == formatted)
        }
    }

    @Test func bomKept() {
        let formatted = JSONFormat.format("\u{FEFF}{\"a\":1}")
        #expect(formatted?.hasPrefix("\u{FEFF}") == true)
        #expect(formatted?.contains("\"a\": 1") == true)
    }
}
