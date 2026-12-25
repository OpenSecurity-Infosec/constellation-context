import Foundation
import Testing
@testable import InkCore

/// 5,000 seeded random edit sequences. After every step the file must
/// encode and open again, bindings must agree on both sides, and no
/// version may go backwards. Undoing everything restores the first board,
/// except shapes somebody else changed by a merge, which keep their
/// merged-in state (selective undo).
@MainActor
struct BoardEditorFuzzTests {

    static let sequenceCount = 5000
    static let stepsPerSequence = 8

    static let initialJSON = """
    {"type":"excalidraw","version":2,"elements":[
    {"id":"box1","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a0","boundElements":[{"type":"text","id":"label1"},{"type":"arrow","id":"arrow1"}]},
    {"id":"label1","type":"text","x":25,"y":17,"width":50,"height":25,"index":"a1","text":"Alpha","originalText":"Alpha","fontSize":20,"fontFamily":1,"lineHeight":1.25,"textAlign":"center","verticalAlign":"middle","containerId":"box1"},
    {"id":"arrow1","type":"arrow","x":100,"y":30,"width":200,"height":0,"index":"a2","points":[[0,0],[200,0]],"startBinding":{"elementId":"box1","focus":0,"gap":1,"fixedPoint":[1,0.5]},"endBinding":{"elementId":"box2","focus":0,"gap":1,"fixedPoint":[0,0.5]},"endArrowhead":"arrow"},
    {"id":"box2","type":"ellipse","x":300,"y":0,"width":100,"height":60,"index":"a3","boundElements":[{"type":"arrow","id":"arrow1"}]},
    {"id":"note1","type":"text","x":0,"y":120,"width":80,"height":25,"index":"a4","text":"Note","originalText":"Note","fontSize":20,"fontFamily":1,"lineHeight":1.25,"textAlign":"left","verticalAlign":"top"}
    ]}
    """

    func summary(_ element: CanvasElement) -> String {
        func refs(_ e: CanvasElement) -> String {
            (e.boundElements ?? []).map { "\($0.type.rawValue):\($0.id)" }.joined(separator: ",")
        }
        switch element {
        case .shape(let s): return "shape \(s.id) x\(s.x) y\(s.y) w\(s.width) h\(s.height) a\(s.angle) kind\(s.shapeKind) groups\(s.groupIds) refs[\(refs(element))] stroke\(s.strokeColor) bg\(s.backgroundColor) w\(s.strokeWidth)"
        case .arrow(let a): return "arrow \(a.id) x\(a.x) y\(a.y) w\(a.width) h\(a.height) pts\(a.points) start\(a.startBinding?.elementId ?? "-") end\(a.endBinding?.elementId ?? "-") refs[\(refs(element))]"
        case .text(let t): return "text \(t.id) x\(t.x) y\(t.y) w\(t.width) h\(t.height) '\(t.text)' container\(t.containerId ?? "-") refs[\(refs(element))]"
        case .stroke(let s): return "stroke \(s.id) x\(s.x) y\(s.y) pts\(s.points.count) refs[\(refs(element))]"
        case .image(let i): return "image \(i.id) x\(i.x) y\(i.y) file\(i.fileId)"
        case .frame(let f): return "frame \(f.id) x\(f.x) y\(f.y)"
        case .unknown(let u): return "unknown \(u.id)"
        }
    }

    func stripped(_ element: CanvasElement) -> CanvasElement {
        var copy = element
        copy.version = 0
        copy.versionNonce = 0
        copy.updated = 0
        copy.index = nil
        return copy
    }

    /// For somebody else's shape: arrow back-references are derived from the
    /// arrows, and undo repairs them to match a restored arrow, so they are
    /// not part of what must not roll back.
    func strippedExternal(_ element: CanvasElement) -> CanvasElement {
        var copy = stripped(element)
        if let refs = copy.boundElements {
            let kept = refs.filter { $0.type != .arrow && $0.type != .text }
            copy.boundElements = kept.isEmpty ? nil : kept
        }
        return copy
    }

    func makeEditor(seed: UInt64) throws -> BoardEditor {
        var tick = 1_700_000_000_000 + Int(seed % 100_000)
        var ids = 0
        var nonces = 0
        var seeds: UInt32 = UInt32(truncatingIfNeeded: seed)
        return BoardEditor(
            file: try BoardFile(Data(Self.initialJSON.utf8)),
            now: { tick += 997; return tick },
            makeID: { ids += 1; return "fuzz-\(ids)" },
            makeNonce: { nonces += 1; return nonces * 31337 + 5 },
            makeSeed: { seeds &+= 11; return seeds }
        )
    }

    func drawShape(_ editor: BoardEditor, _ rng: inout SeededGenerator, tool: BoardTool) {
        let x = Double(Int64(rng.next() % 400))
        let y = Double(Int64(rng.next() % 300))
        let w = Double(20 + rng.next() % 120)
        let h = Double(20 + rng.next() % 100)
        editor.handle(.key(.tool(tool)))
        switch tool {
        case .draw:
            let points = [Point2D(x: x, y: y), Point2D(x: x + w / 2, y: y + h), Point2D(x: x + w, y: y + h / 3)]
            editor.handle(.pointer(EditorPointer(phase: .down, point: points[0])))
            for point in points.dropFirst() {
                editor.handle(.pointer(EditorPointer(phase: .moved, point: point)))
            }
            editor.handle(.pointer(EditorPointer(phase: .up, point: points[2])))
        case .arrow:
            let shapes = editor.visibleElements.filter { ElementGeometry.canBind($0) }
            guard let first = shapes.first, let last = shapes.last else { return }
            editor.handle(.pointer(EditorPointer(phase: .down, point: ElementGeometry.center(of: first))))
            editor.handle(.pointer(EditorPointer(phase: .moved, point: ElementGeometry.center(of: last))))
            editor.handle(.pointer(EditorPointer(phase: .up, point: ElementGeometry.center(of: last))))
        default:
            let start = Point2D(x: x, y: y)
            let end = Point2D(x: x + w, y: y + h)
            editor.handle(.pointer(EditorPointer(phase: .down, point: start)))
            editor.handle(.pointer(EditorPointer(phase: .moved, point: end)))
            editor.handle(.pointer(EditorPointer(phase: .up, point: end)))
        }
    }

    func bindingsAgree(_ editor: BoardEditor) -> String? {
        let elements = editor.file.board.elements
        let byID = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for element in elements where !element.isDeleted {
            if case .arrow(let arrow) = element {
                for binding in [arrow.startBinding, arrow.endBinding].compactMap({ $0 }) {
                    guard let target = byID[binding.elementId], !target.isDeleted else { continue }
                    guard target.boundElements?.contains(where: { $0.id == arrow.id && $0.type == .arrow }) == true else {
                        return "arrow \(arrow.id) binds \(binding.elementId) one way only"
                    }
                }
            }
            if let refs = element.boundElements {
                for ref in refs where ref.type == .arrow {
                    guard let arrowElement = byID[ref.id], !arrowElement.isDeleted,
                          case .arrow(let arrow) = arrowElement else { continue }
                    let bound = [arrow.startBinding?.elementId, arrow.endBinding?.elementId].contains(element.id)
                    guard bound else { return "shape \(element.id) claims arrow \(ref.id) one way only" }
                }
            }
            if case .text(let text) = element, let containerID = text.containerId {
                guard let container = byID[containerID], !container.isDeleted else { continue }
                guard container.boundElements?.contains(where: { $0.id == text.id && $0.type == .text }) == true else {
                    return "text \(text.id) in \(containerID) one way only"
                }
            }
        }
        return nil
    }

    @Test func fiveThousandSeededEditSequences() throws {
        let initial = stripped(try #require(BoardFile(Data(Self.initialJSON.utf8)).board.elements.first))
        _ = initial
        let initialElements = try BoardFile(Data(Self.initialJSON.utf8)).board.elements
        let initialByID = Dictionary(initialElements.map { ($0.id, strippedExternal($0)) }, uniquingKeysWith: { first, _ in first })

        for sequence in 0..<Self.sequenceCount {
            var rng = SeededGenerator(state: 0x5EED_0000 &+ UInt64(sequence * 7919 &+ 1))
            let editor = try makeEditor(seed: UInt64(sequence &+ 1))
            var externalState: [String: CanvasElement] = [:]
            var previousVersions: [String: Int] = [:]
            var failed = false

            func check(_ step: Int, _ op: Int) {
                guard !failed else { return }
                do {
                    let data = try editor.file.encoded()
                    let reopened = try BoardFile(data)
                    guard reopened.board.elements.count == editor.file.board.elements.count else {
                        Issue.record("sequence \(sequence) step \(step) op \(op): reopened count differs"); failed = true; return
                    }
                } catch {
                    Issue.record("sequence \(sequence) step \(step) op \(op): encode/open failed: \(error)"); failed = true; return
                }
                if let problem = bindingsAgree(editor) {
                    Issue.record("sequence \(sequence) step \(step) op \(op): \(problem)"); failed = true; return
                }
                for element in editor.file.board.elements {
                    if let previous = previousVersions[element.id], element.version < previous {
                        Issue.record("sequence \(sequence) step \(step) op \(op): version went backwards for \(element.id)"); failed = true; return
                    }
                    previousVersions[element.id] = element.version
                }
            }

            for step in 0..<Self.stepsPerSequence {
                let op = Int(rng.next() % 12)
                let alive = editor.visibleElements
                switch op {
                case 0: drawShape(editor, &rng, tool: .rectangle)
                case 1: drawShape(editor, &rng, tool: [.ellipse, .diamond, .line, .arrow, .draw][Int(rng.next() % 5)])
                case 2:
                    guard !alive.isEmpty else { continue }
                    editor.setSelection([alive[Int(rng.next() % UInt64(alive.count))].id])
                    editor.handle(.key(.nudge(x: Double(Int64(rng.next() % 41) - 20), y: Double(Int64(rng.next() % 41) - 20))))
                case 3:
                    guard !alive.isEmpty else { continue }
                    editor.setSelection([alive[Int(rng.next() % UInt64(alive.count))].id])
                    editor.rotateSelection(by: Double(Int64(rng.next() % 100) - 50) / 100.0)
                case 4:
                    guard !alive.isEmpty else { continue }
                    let target = alive[Int(rng.next() % UInt64(alive.count))]
                    editor.setSelection([target.id])
                    guard let bounds = editor.selectionBounds else { continue }
                    let corner = Point2D(x: bounds.maxX, y: bounds.maxY)
                    let grown = Point2D(x: corner.x + Double(Int64(rng.next() % 81) - 20),
                                        y: corner.y + Double(Int64(rng.next() % 81) - 20))
                    editor.handle(.pointer(EditorPointer(phase: .down, point: corner)))
                    editor.handle(.pointer(EditorPointer(phase: .moved, point: grown)))
                    editor.handle(.pointer(EditorPointer(phase: .up, point: grown)))
                case 5:
                    guard !alive.isEmpty else { continue }
                    editor.setSelection([alive[Int(rng.next() % UInt64(alive.count))].id])
                    editor.handle(.key(.deleteSelection))
                case 6:
                    editor.handle(.key(.selectAll))
                    if Int(rng.next() % 2) == 0 { editor.handle(.key(.groupSelection)) } else { editor.handle(.key(.ungroupSelection)) }
                case 7:
                    if Int(rng.next() % 3) == 0 && editor.canRedo { editor.handle(.key(.redo)) } else { editor.handle(.key(.undo)) }
                case 8:
                    guard !alive.isEmpty else { continue }
                    editor.setSelection([alive[Int(rng.next() % UInt64(alive.count))].id])
                    editor.handle(.key(.duplicateSelection))
                case 9:
                    do {
                        var remote = try BoardFile(editor.file.encoded())
                        let candidates = remote.board.elements.indices.filter { !remote.board.elements[$0].isDeleted }
                        guard !candidates.isEmpty else { continue }
                        let index = candidates[Int(rng.next() % UInt64(candidates.count))]
                        remote.board.elements[index].x += Double(Int64(rng.next() % 61) - 30)
                        remote.board.elements[index].version += 1
                        remote.board.elements[index].versionNonce = Int(rng.next() % 1_000_000_000) + 1
                        let outcome = try editor.applyRemote(data: remote.encoded())
                        for id in outcome.changedIDs {
                            if let element = editor.element(id: id) {
                                externalState[id] = strippedExternal(element)
                            }
                        }
                    } catch {
                        Issue.record("sequence \(sequence) step \(step): remote merge failed: \(error)"); failed = true
                    }
                case 10:
                    let begun = editor.beginNewText(at: Point2D(x: Double(Int64(rng.next() % 300)), y: Double(Int64(rng.next() % 200))), containerID: nil)
                    if let id = begun.editingTextID {
                        editor.commitText(id: id, text: "Fuzz \(step)")
                    }
                default:
                    guard !alive.isEmpty else { continue }
                    editor.setSelection([alive[Int(rng.next() % UInt64(alive.count))].id])
                    if Int(rng.next() % 2) == 0 { editor.bringToFront() } else { editor.sendToBack() }
                }
                check(step, op)
                if failed { break }
            }
            guard !failed else { return }

            for _ in 0..<200 where editor.canUndo { editor.handle(.key(.undo)) }
            guard !editor.canUndo else {
                Issue.record("sequence \(sequence): undo did not bottom out"); return
            }
            for element in editor.file.board.elements where !element.isDeleted {
                if let external = externalState[element.id] {
                    guard strippedExternal(element) == external else {
                        Issue.record("sequence \(sequence): externally changed \(element.id) was rolled back"); return
                    }
                } else if let initial = initialByID[element.id] {
                    guard strippedExternal(element) == initial else {
                        Issue.record("sequence \(sequence): \(element.id) did not return to the first board\n  now: \(summary(element))\n  was: \(summary(initial))"); return
                    }
                } else {
                    Issue.record("sequence \(sequence): created shape \(element.id) survived undo-all"); return
                }
            }
            for (id, initial) in initialByID where externalState[id] == nil {
                let current = editor.element(id: id)
                guard current?.isDeleted == false, strippedExternal(current!) == initial else {
                    Issue.record("sequence \(sequence): initial shape \(id) missing after undo-all"); return
                }
            }
        }
    }
}
