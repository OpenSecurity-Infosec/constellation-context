import Foundation
import Testing
@testable import InkCore

/// Every way `board` can change must reach `encoded()`: the flag that says
/// so is set by `didSet`, so nested edits, copies and joins are all tried.
@MainActor
struct BoardFileEditFlagTests {
    func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        return try Data(contentsOf: url)
    }

    var fixtureNames: [String] {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".excalidraw") || $0.hasSuffix(".excalidraw.md") }.sorted()
    }

    /// The drawing JSON inside a .excalidraw.md, for tree comparison.
    func treeOf(_ file: BoardFile) throws -> LosslessJSON {
        try tree(file.encoded())
    }

    @Test func uneditedFixturesComeBackByteForByte() throws {
        #expect(!fixtureNames.isEmpty)
        for name in fixtureNames {
            let data = try fixture(name)
            let file = try BoardFile(data)
            #expect(try file.encoded() == data, "\(name)")
        }
    }

    @Test func nestedEditsOfEveryFixtureReachTheSave() throws {
        var edited = 0
        for name in fixtureNames {
            let data = try fixture(name)
            var file = try BoardFile(data)
            guard !file.board.elements.isEmpty else { continue }
            let before = try treeOf(file)
            file.board.elements[0].x += 5
            let saved = try file.encoded()
            let reopened = try BoardFile(saved)
            #expect(reopened.board.elements[0].x == file.board.elements[0].x, "\(name)")
            #expect(saved != data, "\(name)")
            // Every other element's raw tree is as it was.
            let after = try treeOf(reopened)
            let oldElements = before["elements"]?.arrayValue ?? []
            let newElements = after["elements"]?.arrayValue ?? []
            #expect(oldElements.count == newElements.count, "\(name)")
            func withoutIndex(_ element: LosslessJSON) -> LosslessJSON {
                guard case .object(let members) = element else { return element }
                return .object(members.filter { $0.key != "index" })
            }
            for position in oldElements.indices.dropFirst() {
                #expect(withoutIndex(oldElements[position]) == withoutIndex(newElements[position]), "\(name) element \(position)")
            }
            edited += 1
        }
        #expect(edited >= 15)
    }

    @Test func wholeBoardFilesToplevelAndCopyEditsReachTheSave() throws {
        let json = #"{"type":"excalidraw","version":2,"elements":[{"id":"a","type":"rectangle","x":0,"y":0,"width":10,"height":10,"index":"a0","version":1},{"id":"b","type":"rectangle","x":20,"y":0,"width":10,"height":10,"index":"a1","version":1}],"appState":{},"files":{}}"#
        // In-place removals, appends, reversals and files edits.
        var file = try BoardFile(Data(json.utf8))
        file.board.elements.removeFirst()
        file.board.elements.reverse()
        file.board.files["pic"] = ExcalidrawEmbeddedFile(id: "pic", dataURL: "data:image/png;base64,AA==")
        var saved = try BoardFile(file.encoded())
        #expect(saved.board.elements.map(\.id) == ["b"])
        #expect(saved.board.files["pic"] != nil)
        // A copied struct: edits land in the copy only.
        var copy = file
        copy.board.elements[0].x = 99
        saved = try BoardFile(copy.encoded())
        #expect(saved.board.elements[0].x == 99)
        saved = try BoardFile(file.encoded())
        #expect(saved.board.elements[0].x == 20)
        // Whole-board assignment of the same value, then an edit through it.
        var whole = try BoardFile(Data(json.utf8))
        let sameBoard = whole.board
        whole.board = sameBoard
        #expect(try whole.encoded() == Data(json.utf8))
        whole.board.elements[1].y = 7
        saved = try BoardFile(whole.encoded())
        #expect(saved.board.elements[1].y == 7)
    }

    @Test func updateIndexesReachesTheSave() throws {
        let json = #"{"type":"excalidraw","version":2,"elements":[{"id":"a","type":"rectangle","x":0,"y":0,"width":10,"height":10,"version":1},{"id":"b","type":"rectangle","x":20,"y":0,"width":10,"height":10,"version":1}],"appState":{},"files":{}}"#
        var file = try BoardFile(Data(json.utf8))
        _ = file.updateIndexes()
        let reopened = try BoardFile(file.encoded())
        #expect(reopened.board.elements.map(\.index) == file.board.elements.map(\.index))
        #expect(reopened.board.elements.allSatisfy { $0.index != nil })
    }

    @Test func joinSettledDeletionsAndNewFilesReachTheSave() throws {
        let json = #"{"type":"excalidraw","version":2,"elements":[{"id":"a","type":"rectangle","x":0,"y":0,"width":10,"height":10,"index":"a0","version":1,"updated":100},{"id":"b","type":"rectangle","x":20,"y":0,"width":10,"height":10,"index":"a1","version":1,"updated":100}],"appState":{},"files":{}}"#
        // Mine deletes a at t=200; theirs edits a at t=100 (older) -> deletion wins.
        var mine = try BoardFile(Data(json.utf8))
        var theirs = try BoardFile(Data(json.utf8))
        mine.board.elements[0].isDeleted = true
        mine.board.elements[0].version = 2
        mine.board.elements[0].updated = 200
        theirs.board.elements[0].x = 50
        theirs.board.elements[0].version = 2
        theirs.board.elements[0].updated = 100
        theirs.board.files["pic"] = ExcalidrawEmbeddedFile(id: "pic", dataURL: "data:image/png;base64,AA==")
        try mine.join(theirs)
        let saved = try BoardFile(mine.encoded())
        #expect(saved.board.elements.first { $0.id == "a" }?.isDeleted == true, "\(saved.board.elements)")
        #expect(saved.board.files["pic"] != nil)
        // Deletion settling by `updated` is the editor join's work, not
        // `BoardFile.join`'s: the newer edit wins over the older deletion,
        // and the settled shape must reach the save.
        var mine2 = try BoardFile(Data(json.utf8))
        var theirs2 = try BoardFile(Data(json.utf8))
        mine2.board.elements[1].isDeleted = true
        mine2.board.elements[1].version = 2
        mine2.board.elements[1].updated = 100
        theirs2.board.elements[1].x = 77
        theirs2.board.elements[1].version = 2
        theirs2.board.elements[1].updated = 300
        let editor2 = BoardEditor(file: mine2, now: { 500 }, makeNonce: { 42 })
        try editor2.applyRemote(data: theirs2.encoded())
        let saved2 = try BoardFile(editor2.file.encoded())
        let b = try #require(saved2.board.elements.first { $0.id == "b" })
        #expect(!b.isDeleted && b.x == 77, "\(b)")
    }
}
