import Foundation
import Testing
@testable import InkCore

struct RoundTripTests {
    @Test func thereAreAtLeastTwentyFiles() {
        #expect(Fixture.all.count >= 20)
    }

    @Test(arguments: Fixture.all) func aFileWithNoEditsComesBackByteForByte(_ fixture: Fixture) throws {
        #expect(try BoardFile(fixture.data).encoded() == fixture.data)
    }

    /// Every shape in every file is moved, which writes each one out again. Old
    /// files also get the indexes they lack, as Excalidraw would give them.
    @Test(arguments: Fixture.all) func movingAShapeChangesOnlyItsPosition(_ fixture: Fixture) throws {
        var file = try BoardFile(fixture.data)
        var expected = try tree(fixture.data)
        var elements = try #require(expected["elements"]?.arrayValue)
        for index in elements.indices {
            file.board.elements[index].x = Double(1000 + index)
            elements[index].set("x", .number(String(1000 + index)))
        }
        expected.set("elements", .array(elements))

        let saved = try file.encoded()
        #expect(try withoutNewIndexes(tree(saved), expected) == expected)
        #expect(try BoardFile(saved).kind == file.kind)
        #expect(file.kind == (fixture.name.hasSuffix(".md") ? .obsidianMarkdown : .excalidraw))
        if file.kind == .obsidianMarkdown {
            #expect(try surroundings(saved) == surroundings(fixture.data))
        }
        try expectValidForExcalidraw(saved)
    }

    /// Our writer and packer agree with `JSON.stringify` and lz-string to the
    /// byte, so an edit gives a small diff.
    @Test(arguments: Fixture.all.filter { !$0.name.contains("unknown-fields") })
    func anEditTakenBackGivesTheOriginalBytes(_ fixture: Fixture) throws {
        var file = try BoardFile(fixture.data)
        file.board.appState["viewBackgroundColor"] = "#123456"
        var again = try BoardFile(file.encoded())
        again.board.appState = try BoardFile(fixture.data).board.appState
        let result = try again.encoded()
        let original = try json(fixture.data)
        if original.contains(/"index": *"/) {
            #expect(result == fixture.data)
        } else {
            #expect(try json(result).replacing(/,\s*"index": *"[0-9A-Za-z]+"/, with: "") == original)
        }
    }

    @Test(arguments: ["made-unknown-fields.excalidraw", "made-obsidian-unknown-fields.excalidraw.md"])
    func unknownFieldsAndExactNumbersSurviveAnEditOfEverything(_ name: String) throws {
        var file = try BoardFile(try Fixture.named(name).data)
        for index in file.board.elements.indices {
            file.board.elements[index].y += 5
            file.board.elements[index].strokeColor = "#ff0000"
            file.board.elements[index].opacity = 0.57
        }
        file.board.appState["viewBackgroundColor"] = "#000000"
        file.board.files["pixel"]?.lastRetrieved = 7
        file.board.source = "https://example.com/other"
        let saved = try tree(file.encoded())

        #expect(saved["futureTop"]?["a"] == .array([.number("1.0"), .number("1e3"), .number("-0.0"), .number("9007199254740993")]))
        #expect(saved["version"] == .number("3"))
        #expect(saved["appState"]?["futureState"]?["level"] == .number("0.10"))
        #expect(saved["files"]?["pixel"]?["futureFile"] == .array([.number("1")]))
        #expect(saved["files"]?["pixel"]?["lastRetrieved"] == .number("7"))

        let elements = try #require(saved["elements"]?.arrayValue)
        let box = elements[0]
        #expect(box["seed"] == .number("4294967301"))
        #expect(box["version"] == .number("9007199254740993"))
        #expect(box["versionNonce"] == .number("2147483647"))
        #expect(box["x"] == .number("10.0"))
        #expect(box["y"] == .number("5.1"))
        #expect(box["opacity"] == .number("57"))
        #expect(box["roughness"] == .number("1.5"))
        #expect(box["fillStyle"] == .string("future-fill"))
        #expect(box["strokeStyle"] == .string("wavy"))
        #expect(box["groupIds"] == .array([.string("g1"), .number("7")]))
        #expect(box["roundness"]?["futureCorner"] == .string("soft"))
        #expect(box["boundElements"]?.arrayValue?.count == 2)
        #expect(box["customData"]?["tool"]?["x"] == .number("1.50"))
        #expect(box["futureElement"]?["deep"]?.arrayValue?.last == .string("éé/"))
        #expect(elements[1]["startArrowhead"] == .string("cardinality_one_or_many"))
        #expect(elements[1]["startBinding"]?["mode"] == .string("orbit"))
        #expect(elements[1]["startBinding"]?["focus"] == nil)
        #expect(elements[2]["pressures"] == .array([]))
        #expect(elements[2]["customData"] == nil)
        #expect(elements[4]["petals"] == .number("5"))
    }

    @Test func editsInsideAShapeKeepTheirNeighbours() throws {
        var file = try BoardFile(try Fixture.named("made-unknown-fields.excalidraw").data)
        guard case .shape(var box) = file.board.elements[0], case .arrow(var arrow) = file.board.elements[1] else {
            Issue.record("unexpected shapes")
            return
        }
        box.boundElements?.insert(BoundElementRef(id: "label", type: .text), at: 0)
        arrow.startBinding?.elementId = "next"
        arrow.points[1].x = 150
        file.board.elements[0] = .shape(box)
        file.board.elements[1] = .arrow(arrow)
        let elements = try #require(try tree(file.encoded())["elements"]?.arrayValue)

        let bound = try #require(elements[0]["boundElements"]?.arrayValue)
        try #require(bound.map { $0["id"]?.stringValue } == ["label", "arrow", nil])
        #expect(bound[1]["futureSide"] == .string("left"))
        #expect(bound[2]["future"] == .string("entry"))
        #expect(elements[1]["startBinding"]?["elementId"] == .string("next"))
        #expect(elements[1]["startBinding"]?["mode"] == .string("orbit"))
        #expect(elements[1]["points"] == .array([
            .array([.number("0"), .number("0"), .number("0.5")]),
            .array([.number("150"), .number("0"), .number("0.7")]),
        ]))
    }

    @Test(arguments: ["made-every-shape.excalidraw", "made-obsidian-compressed.excalidraw.md"])
    func addingRemovingAndReorderingShapes(_ name: String) throws {
        let fixture = try Fixture.named(name)
        let before = try #require(try tree(fixture.data)["elements"]?.arrayValue)
        var file = try BoardFile(fixture.data)
        file.board.elements.removeFirst()
        file.board.elements.reverse()
        file.board.elements += [
            .shape(ShapeElement(id: "new-box", x: 1.5, width: 20, height: 10, opacity: 0.29, seed: .max)),
            .shape(ShapeElement(id: "new-line", width: 5, height: 5, shapeKind: .line)),
            .arrow(ArrowElement(id: "new-arrow", width: 5, height: 5, startElementId: "new-box")),
            .stroke(StrokeElement(id: "new-ink", points: [StrokePoint(x: 1, y: 2), StrokePoint(x: 3, y: 4)])),
            .text(TextElement(id: "new-text", text: "Hi \"there\"\n\u{1} ✏️")),
        ]
        let saved = try file.encoded()
        let after = try #require(try tree(saved)["elements"]?.arrayValue)
        func withoutIndex(_ shape: LosslessJSON) -> LosslessJSON {
            var shape = shape
            shape.set("index", nil)
            return shape
        }
        #expect(after.prefix(before.count - 1).map(withoutIndex) == before.dropFirst().reversed().map(withoutIndex))
        #expect(after[before.count - 1]["opacity"] == .number("29"))
        #expect(after[before.count - 1]["seed"] == .number("4294967295"))
        #expect(after.last?["text"] == .string("Hi \"there\"\n\u{1} ✏️"))
        try expectValidForExcalidraw(saved)
    }

    @Test func changedWordsInAnObsidianBoardAreReported() throws {
        var file = try BoardFile(try Fixture.named("made-obsidian-json.excalidraw.md").data)
        #expect(file.textMissingFromMarkdown.isEmpty)
        for case .text(var text) in file.board.elements where text.text == "then" {
            text.text = "later"
            text.originalText = "later"
            let index = try #require(file.board.elements.firstIndex { $0.id == text.id })
            file.board.elements[index] = .text(text)
            #expect(file.textMissingFromMarkdown == [text.id])
        }
        #expect(file.textMissingFromMarkdown.count == 1)
    }

    @Test(arguments: Fixture.all) func everyShapeInARealFileIsReadable(_ fixture: Fixture) throws {
        let file = try BoardFile(fixture.data)
        #expect(file.unreadableShapes.isEmpty)
        #expect(file.shapesWithUnclearReferences.isEmpty)
    }

    @Test(arguments: Fixture.all) func everyFileCanBeDrawn(_ fixture: Fixture) throws {
        #expect(SVGExporter.export(board: try BoardFile(fixture.data).board).hasSuffix("</svg>"))
    }
}
