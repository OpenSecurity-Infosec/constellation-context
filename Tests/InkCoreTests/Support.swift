import Foundation
import Testing
@testable import InkCore

struct Fixture: CustomTestStringConvertible, Sendable {
    let name: String
    let data: Data
    var testDescription: String { name }

    static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")

    static let all: [Fixture] = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.contains(".excalidraw") }.sorted().compactMap { name in
            (try? Data(contentsOf: folder.appending(path: name))).map { Fixture(name: name, data: $0) }
        }
    }()

    static func named(_ name: String) throws -> Fixture {
        try #require(all.first { $0.name == name })
    }
}

/// The JSON in a file, read without `BoardFile`'s editing code.
func tree(_ data: Data) throws -> LosslessJSON {
    let bytes = [UInt8](data)
    let json = bytes.first == UInt8(ascii: "{") ? bytes : try ObsidianDrawing(bytes).json()
    return try LosslessJSON(parsing: json)
}

/// The text of the JSON in a file.
func json(_ data: Data) throws -> String {
    let bytes = [UInt8](data)
    return String(decoding: bytes.first == UInt8(ascii: "{") ? bytes : try ObsidianDrawing(bytes).json(), as: UTF8.self)
}

/// `saved` without the indexes that `original` does not have. Every shape in
/// `saved` must have one.
func withoutNewIndexes(_ saved: LosslessJSON, _ original: LosslessJSON) throws -> LosslessJSON {
    var saved = saved
    var shapes = try #require(saved["elements"]?.arrayValue)
    for (position, before) in try #require(original["elements"]?.arrayValue).enumerated() where position < shapes.count {
        #expect(shapes[position]["index"]?.stringValue?.isEmpty == false)
        if before["index"]?.stringValue == nil { shapes[position].set("index", before["index"]) }
    }
    saved.set("elements", .array(shapes))
    return saved
}

/// The Markdown around the drawing, cut at the fences by hand.
func surroundings(_ data: Data) throws -> [String] {
    let text = String(decoding: data, as: UTF8.self)
    let open = try #require(text.range(of: "```json", options: .backwards) ?? text.range(of: "```compressed-json", options: .backwards))
    let close = try #require(text.range(of: "```", options: .backwards))
    return [String(text[..<open.upperBound]), String(text[close.lowerBound...])]
}

/// The rules in Excalidraw's JSON schema page and its own `isValidExcalidrawData`.
func expectValidForExcalidraw(_ data: Data, _ comment: Comment? = nil) throws {
    let bytes = [UInt8](data)
    let json = bytes.first == UInt8(ascii: "{") ? data : Data(try ObsidianDrawing(bytes).json())
    // Apple's parser, not ours, so a mistake in ours cannot hide itself.
    let root = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any], comment)
    #expect(root["type"] as? String == "excalidraw", comment)
    #expect(root["version"] is NSNumber, comment)
    #expect(root["appState"] == nil || root["appState"] is [String: Any], comment)
    #expect(root["files"] == nil || root["files"] is [String: Any], comment)
    let elements = try #require(root["elements"] as? [[String: Any]], comment)
    var ids: Set<String> = []
    for element in elements {
        let id = try #require(element["id"] as? String, comment)
        #expect(ids.insert(id).inserted, comment)
        let type = try #require(element["type"] as? String, comment)
        for key in ["x", "y", "width", "height"] { #expect(element[key] is NSNumber, comment) }
        if ["arrow", "line", "freedraw"].contains(type) {
            let points = try #require(element["points"] as? [[NSNumber]], comment)
            #expect(points.allSatisfy { $0.count >= 2 }, comment)
        }
        if type == "text" { #expect(element["text"] is String, comment) }
        if type == "image" { #expect(element["fileId"] is String, comment) }
    }
}

/// Fixed seeds, so a failure can be run again.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
