import Foundation
import Testing
@testable import InkCore

/// A board made of made-up shapes, and the gestures to edit it with.
@MainActor
enum Kit {
    static func board(_ shapes: String = "", files: String = "{}") throws -> BoardFile {
        try BoardFile(Data(##"{"type":"excalidraw","version":2,"elements":[\##(shapes)],"appState":{"viewBackgroundColor":"#ffffff"},"files":\##(files)}"##.utf8))
    }

    /// Every run makes the same ids, so a failure can be repeated.
    static func editor(_ file: BoardFile? = nil, name: String = "me", from start: Int = 1_700_000_000_000) throws -> BoardEditor {
        var (tick, ids, nonces, seeds) = (start, 0, name.utf8.reduce(0) { $0 * 7 + Int($1) }, UInt32(5))
        return BoardEditor(
            file: try file ?? board(), now: { tick += 1000; return tick }, makeID: { ids += 1; return "\(name)-\(ids)" },
            makeNonce: { nonces = (nonces * 48271 + 11) % 2_147_483_647; return nonces }, makeSeed: { seeds += 7; return seeds })
    }

    static func rect(_ id: String, _ x: Double, _ y: Double, _ w: Double = 100, _ h: Double = 60, index: String, more: String = "") -> String {
        #"{"id":"\#(id)","type":"rectangle","x":\#(x),"y":\#(y),"width":\#(w),"height":\#(h),"index":"\#(index)","version":1,"versionNonce":1\#(more)}"#
    }
}

extension BoardEditor {
    func pointer(_ phase: EditorPointer.Phase, _ x: Double, _ y: Double, _ modifiers: EditorModifiers = []) {
        handle(.pointer(EditorPointer(phase: phase, point: Point2D(x: x, y: y), modifiers: modifiers)))
    }

    @discardableResult
    func draw(_ tool: BoardTool, _ x: Double, _ y: Double, _ x2: Double, _ y2: Double, _ modifiers: EditorModifiers = []) -> String {
        handle(.key(.tool(tool)))
        pointer(.down, x, y, modifiers)
        pointer(.moved, (x + x2) / 2, (y + y2) / 2, modifiers)
        pointer(.up, x2, y2, modifiers)
        return selection.first ?? ""
    }

    @discardableResult
    func write(_ words: String, at x: Double = 0, _ y: Double = 0, in container: String? = nil) -> String {
        let id = beginNewText(at: Point2D(x: x, y: y), containerID: container).editingTextID ?? ""
        commitText(id: id, text: words)
        return id
    }

    /// What somebody else does with a copy of this board, then joined here.
    func joinOther(_ change: (BoardEditor) throws -> Void) throws {
        // Their clock goes on from here: what they do comes after what is there.
        let other = try Kit.editor(BoardFile(file.encoded()), name: "other\(revision)",
                                   from: max(1_700_000_000_000, file.board.elements.map(\.updated).max() ?? 0))
        try change(other)
        try applyRemote(data: other.file.encoded())
    }

    func text(_ id: String) -> TextElement? { element(id: id)?.asText }
    func arrow(_ id: String) -> ArrowElement? { element(id: id)?.asArrow }
    func path(_ id: String) -> [Point2D] { element(id: id).flatMap(BoardGeometry.path) ?? [] }

    /// What is wrong with the links between shapes, if anything is.
    var brokenLink: String? {
        let byID = Dictionary(file.board.elements.map { ($0.id, $0) }) { first, _ in first }
        for element in file.board.elements where !element.isDeleted {
            for anchor in element.anchors {
                guard let target = byID[anchor], !target.isDeleted else { continue }
                if target.boundElements?.contains(where: { $0.id == element.id }) != true { return "\(anchor) does not list \(element.id)" }
            }
            for link in element.boundElements ?? [] {
                if let other = byID[link.id], !other.isDeleted, !other.anchors.contains(element.id) {
                    return "\(element.id) lists \(link.id), which does not hang on it"
                }
            }
        }
        return nil
    }
}
