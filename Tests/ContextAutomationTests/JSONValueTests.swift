import Foundation
import Testing
import ContextAutomation

private func decode(_ json: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
}

@Test func jsonValueDecodesTypedValues() throws {
    let value = try decode(#"{"s":"x","i":42,"n":1.5,"b":true,"a":[1,"two"],"o":{"k":false},"z":null}"#)
    let object = try #require(value.objectValue)
    #expect(object["s"] == .string("x"))
    #expect(object["i"] == .integer(42))
    #expect(object["n"] == .number(1.5))
    #expect(object["b"] == .bool(true))
    #expect(object["a"] == .array([.integer(1), .string("two")]))
    #expect(object["o"] == .object(["k": .bool(false)]))
    #expect(object["z"] == .null)
    // Booleans are not numbers, and numbers are not booleans.
    #expect(object["b"]?.doubleValue == nil)
    #expect(object["b"]?.integerValue == nil)
    #expect(object["i"]?.boolValue == nil)
    #expect(object["i"]?.doubleValue == 42)
    #expect(try decode("true") == .bool(true))
    #expect(try decode("1") == .integer(1))
    #expect(try decode("1.5") == .number(1.5))
    #expect(try decode(#""x""#) == .string("x"))
    #expect(try decode("null") == .null)
}

@Test func jsonValueRoundTrips() throws {
    let value = JSONValue.object([
        "s": .string("x"), "i": .integer(-3), "n": .number(2.5),
        "b": .bool(false), "a": .array([.null]), "o": .object([:]),
    ])
    let data = try JSONEncoder().encode(value)
    #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
}

@Test func argumentHelpersNameTheArgumentAndExpectedType() {
    do {
        _ = try [String: JSONValue]().requiredString("project")
        Issue.record("missing argument must throw")
    } catch let error as ToolError {
        #expect(error.message == "Missing required argument `project`: expected a string.")
    } catch { Issue.record("wrong error type") }

    do {
        _ = try ["project": JSONValue.integer(3)].requiredString("project")
        Issue.record("wrong type must throw")
    } catch let error as ToolError {
        #expect(error.message == "Argument `project` must be a string, got integer.")
    } catch { Issue.record("wrong error type") }

    do {
        _ = try ["count": JSONValue.bool(true)].requiredNumber("count")
        Issue.record("a bool must not pass as a number")
    } catch let error as ToolError {
        #expect(error.message == "Argument `count` must be a number, got boolean.")
    } catch { Issue.record("wrong error type") }

    do {
        _ = try ["ratio": JSONValue.number(1.5)].requiredInteger("ratio")
        Issue.record("a fractional number must not pass as an integer")
    } catch let error as ToolError {
        #expect(error.message == "Argument `ratio` must be an integer, got number.")
    } catch { Issue.record("wrong error type") }
}

@Test func closestNamesRankByDistanceThenPrefix() {
    #expect(ClosestNames.rank("Alph", among: ["Beta", "Alpine", "Alpha"]) == ["Alpha", "Alpine", "Beta"])
    #expect(ClosestNames.unknownMessage(kind: "project", query: "Alph", candidates: ["Alpha", "Alpine", "Beta"])
        == "No project called Alph. Closest: Alpha, Alpine, Beta.")
    #expect(ClosestNames.unknownMessage(kind: "project", query: "Alph", candidates: [])
        == "No project called Alph. There are no projects yet.")
    #expect(ClosestNames.editDistance("kitten", "sitting") == 3)
    #expect(ClosestNames.editDistance("", "abc") == 3)
    #expect(ClosestNames.editDistance("abc", "abc") == 0)
}

@Test func echoedTextIsCutToASaneLength() {
    let long = String(repeating: "x", count: 100)
    let shown = truncatedForMessage(long)
    #expect(shown.hasSuffix("…"))
    #expect(shown.count == 61)
    #expect(truncatedForMessage("  a\nb  ") == "a b")
}
