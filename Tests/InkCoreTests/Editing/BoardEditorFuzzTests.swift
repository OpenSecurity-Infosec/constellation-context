import Foundation
import Testing
@testable import InkCore

/// Random editing, from seeds that are always the same. A normal run is short;
/// `CONTEXT_FUZZ=1` runs all 300 and 400 seeds, and 5 five times as many.
@MainActor
struct BoardEditorFuzzTests {
    static let factor = ProcessInfo.processInfo.environment["CONTEXT_FUZZ"].flatMap(Double.init) ?? 0.2

    struct Failure: Error, CustomStringConvertible { let description: String }

    static let start = """
    {"type":"excalidraw","version":2,"appState":{"viewBackgroundColor":"#ffffff"},"files":{},"elements":[
    {"id":"box1","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a0","version":1,"versionNonce":1,"boundElements":[{"type":"text","id":"label1"},{"type":"arrow","id":"arrow1"}]},
    {"id":"label1","type":"text","x":25,"y":17,"width":50,"height":25,"index":"a1","version":1,"versionNonce":2,"text":"Alpha","originalText":"Alpha","fontSize":20,"fontFamily":1,"lineHeight":1.25,"textAlign":"center","verticalAlign":"middle","containerId":"box1"},
    {"id":"arrow1","type":"arrow","x":100,"y":30,"width":200,"height":40,"index":"a2","version":1,"versionNonce":3,"points":[[0,0],[80,40],[200,0]],"startBinding":{"elementId":"box1","focus":0,"gap":1},"endBinding":{"elementId":"box2","focus":0,"gap":1},"endArrowhead":"arrow"},
    {"id":"box2","type":"ellipse","x":300,"y":0,"width":100,"height":60,"index":"a3","version":1,"versionNonce":4,"boundElements":[{"type":"arrow","id":"arrow1"}]},
    {"id":"frame1","type":"frame","x":-50,"y":200,"width":300,"height":200,"index":"a4","version":1,"versionNonce":5,"name":"Plan"},
    {"id":"note1","type":"text","x":0,"y":220,"width":80,"height":25,"index":"a5","version":1,"versionNonce":6,"text":"Note","originalText":"Note","fontSize":20,"fontFamily":1,"lineHeight":1.25,"textAlign":"left","verticalAlign":"top","frameId":"frame1"}
    ]}
    """

    /// One finished step on the board, chosen at random.
    func step(_ editor: BoardEditor, _ rng: inout SeededGenerator) {
        func random(_ limit: Int) -> Int { Int(rng.next() % UInt64(limit)) }
        func place() -> Point2D { Point2D(x: Double(random(500) - 60), y: Double(random(400) - 40)) }
        func pick() { if let one = editor.visibleElements.randomElement(using: &rng) { editor.setSelection([one.id]) } }
        switch random(15) {
        case 0, 1:
            let (from, to) = (place(), place())
            editor.draw([.rectangle, .ellipse, .diamond, .line, .draw][random(5)], from.x, from.y, to.x, to.y)
        case 2, 3:
            // Mostly from one shape to another.
            let ends = (0..<2).map { _ in editor.visibleElements.randomElement(using: &rng).map(BoardGeometry.center) ?? place() }
            editor.draw(.arrow, ends[0].x, ends[0].y, ends[1].x, ends[1].y)
        case 4, 5:
            pick()
            editor.moveSelection(by: Point2D(x: Double(random(81) - 40), y: Double(random(81) - 40)))
        case 6:
            pick()
            editor.rotateSelection(by: Double(random(100) - 50) / 100)
        case 7:
            pick()
            guard let corner = editor.selectionFrame?.handles(zoom: 1)[.bottomRight] else { return }
            editor.pointer(.down, corner.x, corner.y)
            editor.pointer(.up, corner.x + Double(random(121) - 50), corner.y + Double(random(121) - 50))
        case 8:
            pick()
            editor.deleteSelection()
        case 9:
            pick()
            editor.duplicateSelection()
        case 10:
            editor.setSelection((0..<3).compactMap { _ in editor.visibleElements.randomElement(using: &rng)?.id })
            editor.handle(.key(random(3) == 0 ? .ungroupSelection : .groupSelection))
        case 11:
            pick()
            if random(2) == 0 { editor.bringToFront() } else { editor.sendToBack() }
        case 12, 13:
            guard let one = editor.visibleElements.randomElement(using: &rng) else { return }
            guard let id = editor.beginTextEditing(hitID: one.id).editingTextID else { return }
            editor.commitText(id: id, text: ["", "Lift", "Lift to the second floor", "Way in\nand out"][random(4)])
        default:
            pick()
            editor.setSelectionBackgroundColor(["#ffc9c9", "#b2f2bb", "transparent"][random(3)])
        }
    }

    /// Every step must leave a file that opens again, with links that agree.
    func check(_ editor: BoardEditor, _ versions: inout [String: Int], _ place: String) throws {
        let again = try BoardFile(editor.file.encoded())
        guard again.board.elements.count == editor.file.board.elements.count else { throw Failure(description: "\(place): shapes lost") }
        if let link = editor.brokenLink { throw Failure(description: "\(place): \(link)") }
        for element in editor.file.board.elements {
            guard element.version >= versions[element.id] ?? 0 else { throw Failure(description: "\(place): version of \(element.id) went back") }
            versions[element.id] = element.version
        }
    }

    func state(_ editor: BoardEditor) -> [String: CanvasElement] {
        Dictionary(uniqueKeysWithValues: editor.file.board.elements.filter { !$0.isDeleted }.map { ($0.id, $0) })
    }

    /// Undoing everything gives the first board back, and redoing everything
    /// the last one.
    @Test func oneEditorUndoesAndRedoesEverything() async throws {
        for seed in 0..<Int(300 * Self.factor) {
            // Others are waiting for the main thread.
            await Task.yield()
            var rng = SeededGenerator(state: 0x5EED_0000 &+ UInt64(seed) &* 7919)
            let editor = try Kit.editor(BoardFile(Data(Self.start.utf8)))
            let first = state(editor)
            var versions: [String: Int] = [:]
            for count in 0..<12 {
                step(editor, &rng)
                try check(editor, &versions, "seed \(seed) step \(count)")
                if rng.next() % 5 == 0 { editor.undo() }
                if rng.next() % 8 == 0 { editor.redo() }
            }
            while editor.canRedo { editor.redo() }
            let last = state(editor)
            func expect(_ wanted: [String: CanvasElement], _ what: String) throws {
                try check(editor, &versions, "seed \(seed) \(what)")
                let now = state(editor)
                for id in Set(now.keys).union(wanted.keys) {
                    guard let one = now[id], let two = wanted[id], BoardEditor.isSame(one, two, links: false), one.index == two.index else {
                        throw Failure(description: "seed \(seed): \(id) is wrong after \(what)\nnow \(String(describing: now[id]))\nnot \(String(describing: wanted[id]))")
                    }
                }
            }
            while editor.canUndo { editor.undo() }
            try expect(first, "undo")
            while editor.canRedo { editor.redo() }
            try expect(last, "redo")
        }
    }

    /// Two people on one board, sending each other the whole file now and then,
    /// also while the other is dragging, drawing or typing.
    @Test func twoEditorsAgreeAndUndoOnlyTheirOwn() async throws {
        // The last one once went wrong, and few others get there.
        for seed in Array(0..<Int(400 * Self.factor)) + [7063] {
            // Others are waiting for the main thread.
            await Task.yield()
            var rng = SeededGenerator(state: 0xBEEF_0000 &+ UInt64(seed) &* 104_729)
            let editors = try ["ann", "ben"].map { try Kit.editor(BoardFile(Data(Self.start.utf8)), name: $0) }
            var versions: [[String: Int]] = [[:], [:]]
            /// Who made each shape what it is, and who put it at its place in
            /// the order, as each side has it.
            struct Maker { var shape: Int?, place: Int? }
            var makers: [[String: Maker]] = [[:], [:]]

            /// Does something on one side and notes who changed what. A shape of
            /// which only the links were put right stays the work of its maker.
            func act(_ who: Int, by maker: (String) -> Maker, _ change: () throws -> Void) rethrows {
                let before = Dictionary(uniqueKeysWithValues: editors[who].file.board.elements.map { ($0.id, $0) })
                try change()
                for element in editors[who].file.board.elements {
                    let old = before[element.id]
                    let new = maker(element.id)
                    if old.map({ BoardEditor.isSame($0, element, links: false) }) != true { makers[who][element.id, default: Maker()].shape = new.shape }
                    if old?.index != element.index { makers[who][element.id, default: Maker()].place = new.place }
                }
            }
            func act(_ who: Int, _ change: () throws -> Void) rethrows { try act(who, by: { _ in Maker(shape: who, place: who) }, change) }
            func undo(_ who: Int, _ place: String) throws {
                let editor = editors[who]
                let (before, made) = (editor.file.board.elements, makers[who])
                act(who) { editor.undo() }
                for old in before {
                    let new = editor.file.board.elements.first { $0.id == old.id }
                    let isKept = made[old.id]?.shape != 1 - who || new.map { BoardEditor.isSame(old, $0, links: false) } == true
                    guard isKept, made[old.id]?.place != 1 - who || new?.index == old.index else {
                        throw Failure(description: "\(place): undo changed \(old.id), which is not theirs\nwas \(old)\nnow \(String(describing: editor.element(id: old.id)))")
                    }
                }
            }
            func join(_ who: Int) throws {
                let data = try editors[1 - who].file.encoded()
                let theirs = makers[1 - who]
                try act(who, by: { theirs[$0] ?? Maker() }) { try editors[who].applyRemote(data: data) }
            }

            for count in 0..<24 {
                let who = Int(rng.next() % 2)
                let editor = editors[who]
                let place = "seed \(seed) step \(count)"
                func random(_ limit: Int) -> Double { Double(rng.next() % UInt64(limit)) }
                if let id = editor.editingTextID {
                    switch Int(random(4)) {
                    case 0: try join(who)
                    case 1: editor.cancelText()
                    default: act(who) { editor.commitText(id: id, text: "Typed \(count)") }
                    }
                } else if editor.isInteracting {
                    switch Int(random(5)) {
                    case 0, 1: try join(who)
                    case 2: editor.pointer(.moved, random(500), random(400))
                    case 3: act(who) { editor.pointer(.up, random(500), random(400)) }
                    default: editor.handle(.key(.escape))
                    }
                } else {
                    switch Int(random(10)) {
                    case 0, 1: try join(who)
                    case 2, 3: try undo(who, place)
                    case 4: act(who) { editor.redo() }
                    case 5:
                        // Left open: a drag, a new shape or a text.
                        let tool: BoardTool = [.select, .select, .rectangle, .arrow, .draw][Int(random(5))]
                        editor.handle(.key(.tool(tool)))
                        let middle = editor.visibleElements.randomElement(using: &rng).map(BoardGeometry.center) ?? .zero
                        editor.pointer(.down, middle.x, middle.y)
                        editor.pointer(.moved, middle.x + random(90), middle.y + random(90))
                    case 6: _ = editor.beginTextEditing(hitID: editor.visibleElements.randomElement(using: &rng)?.id ?? "")
                    default: act(who) { step(editor, &rng) }
                    }
                }
                try check(editor, &versions[who], place)
            }
            for (who, editor) in editors.enumerated() {
                act(who) { editor.finishGesture() }
                editor.cancelText()
            }
            func settle(_ place: String) throws {
                try join(0)
                try join(1)
                try join(0)
                guard try editors[0].file.encoded() == editors[1].file.encoded() else { throw Failure(description: "\(place): the two boards differ") }
                for who in 0...1 { try check(editors[who], &versions[who], place) }
            }
            try settle("seed \(seed)")
            // One takes everything back that can be; the other keeps theirs.
            while editors[0].canUndo { try undo(0, "seed \(seed) at the end") }
            try settle("seed \(seed) after undo")
        }
    }
}
