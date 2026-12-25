import Foundation

public enum BoardFileError: Error, Equatable {
    /// More than `BoardFile.maximumBytes`, on disk or once unpacked.
    case tooLarge
    /// Nested too deeply or holding too many values.
    case tooComplex
    case malformedJSON(offset: Int)
    /// Markdown without an Excalidraw drawing block in it.
    case noDrawingBlock
    /// The `compressed-json` block cannot be unpacked.
    case damagedCompressedDrawing
    /// JSON, but not an Excalidraw drawing.
    case notADrawing(String)
    /// A shape that is too far away or too big to draw.
    case shapeOutOfRange(element: Int)
    /// An edit left a number that JSON cannot hold, such as infinity.
    case unwritableNumber
}

/// One whiteboard file: `Name.excalidraw`, or Obsidian's `Name.excalidraw.md`.
///
/// Change `board`, then write `encoded()`. The file keeps the kind it was
/// opened as. Everything the edit did not touch keeps its value, its order and
/// its digits, and a file with no edits comes back byte for byte. This type
/// never reads or writes the disk.
public struct BoardFile: Sendable {
    public enum Kind: Equatable, Sendable {
        case excalidraw
        case obsidianMarkdown
    }

    /// Check a file's size against this before reading it into memory.
    public static let maximumBytes = 100_000_000
    /// Excalidraw itself stops drawing long before this many pixels.
    static let maximumCoordinate = 1e7

    public var kind: Kind { container == nil ? .excalidraw : .obsidianMarkdown }
    public var board: BoardDocument

    private let container: ObsidianDrawing?
    private let layout: Layout
    private var source: Data
    private var root: LosslessJSON
    /// `board` as it was read from `root`.
    private var opened: BoardDocument

    public init(_ data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw BoardFileError.tooLarge }
        let bytes = [UInt8](data)
        let first = bytes.first { ![0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF].contains($0) }
        let isJSON = first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
        container = isJSON ? nil : try ObsidianDrawing(bytes)
        let json = try container?.json() ?? bytes
        layout = Layout(json)
        root = try LosslessJSON(parsing: Array(json[layout.body]))
        source = data
        opened = try Self.board(from: root)
        board = opened
    }

    /// The bytes to save.
    public func encoded() throws -> Data {
        if board == opened { return source }
        return Data(try bytes(for: currentRoot()))
    }

    /// Text shapes whose words changed since the file was opened, or that were
    /// added. Obsidian's plugin reads words from the `## Text Elements` list in
    /// the Markdown, which `encoded()` leaves alone, and may put the old words
    /// back. Always empty for `.excalidraw`.
    public var textMissingFromMarkdown: [String] {
        guard container != nil else { return [] }
        func words(_ board: BoardDocument) -> [String: String] {
            var result: [String: String] = [:]
            for case .text(let text) in board.elements where !text.isDeleted {
                result[text.id] = text.originalText ?? text.text
            }
            return result
        }
        let before = words(opened)
        return words(board).filter { before[$0.key] != $0.value }.keys.sorted()
    }

    // MARK: - Sharing

    /// Every shape, deleted ones too, as it would be saved. This is what to
    /// send to other people on the same board.
    public func elements() throws -> [LosslessJSON] {
        try currentRoot()["elements"]?.arrayValue ?? []
    }

    /// Takes in shapes from someone else. See `BoardMerge` for the rule.
    public mutating func merge(_ incoming: [LosslessJSON]) throws {
        let local = try elements()
        let merged = BoardMerge.merge(BoardMerge.indexed(local), incoming)
        guard merged != local else { return }
        var next = try currentRoot()
        next.set("elements", .array(merged))
        let document = try Self.board(from: next)
        source = Data(try bytes(for: next))
        root = next
        opened = document
        board = document
    }

    // MARK: - Private

    private func currentRoot() throws -> LosslessJSON {
        if board == opened { return root }
        return try root.applying(
            from: .object(ExcalidrawCodec.encodeJSONObject(opened)),
            to: .object(ExcalidrawCodec.encodeJSONObject(board))
        )
    }

    private func bytes(for root: LosslessJSON) throws -> [UInt8] {
        let json = layout.write(root)
        return try container?.replacing(json: json) ?? json
    }

    private static func board(from root: LosslessJSON) throws -> BoardDocument {
        guard case .object(let fields) = root.jsonValue else {
            throw BoardFileError.notADrawing("The file is not a JSON object.")
        }
        guard fields["type"]?.stringValue == "excalidraw" else {
            throw BoardFileError.notADrawing("The type is not excalidraw.")
        }
        let document: BoardDocument
        do {
            document = try ExcalidrawCodec.decode(root: fields)
        } catch let error as ExcalidrawCodecError {
            throw BoardFileError.notADrawing(error.errorDescription ?? "")
        }
        // Drawing code turns sizes into step counts. A size like 1e300 would
        // stop the app or never finish.
        for (index, element) in document.elements.enumerated() {
            var numbers = [element.x, element.y, element.width, element.height, element.angle, element.strokeWidth]
            switch element {
            case .stroke(let stroke): numbers += stroke.points.flatMap { [$0.x, $0.y] }
            case .shape(let shape): numbers += shape.points.flatMap { [$0.x, $0.y] }
            case .arrow(let arrow): numbers += arrow.points.flatMap { [$0.x, $0.y] }
            case .text(let text): numbers += [text.fontSize, text.lineHeight ?? 0]
            default: break
            }
            guard numbers.allSatisfy({ abs($0) <= maximumCoordinate }) else {
                throw BoardFileError.shapeOutOfRange(element: index)
            }
        }
        return document
    }
}

/// How the JSON was laid out: what surrounds it, and how it is indented.
private struct Layout: Sendable {
    let body: Range<Int>
    private let before: [UInt8]
    private let after: [UInt8]
    private let indent: String

    init(_ json: [UInt8]) {
        func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }
        var start = json.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        while start < json.count, isSpace(json[start]) { start += 1 }
        var end = json.count
        while end > start, isSpace(json[end - 1]) { end -= 1 }
        body = start..<end
        before = Array(json[..<start])
        after = Array(json[end...])

        // The white space after the opening brace is one level of indent.
        var cursor = start + 1
        var sawNewLine = false
        var spaces: [UInt8] = []
        while cursor < end, isSpace(json[cursor]) {
            if json[cursor] == 0x0A {
                sawNewLine = true
                spaces = []
            } else if json[cursor] != 0x0D {
                spaces.append(json[cursor])
            }
            cursor += 1
        }
        indent = sawNewLine ? String(decoding: spaces, as: UTF8.self) : ""
    }

    func write(_ root: LosslessJSON) -> [UInt8] {
        before + root.encoded(indent: indent) + after
    }
}
