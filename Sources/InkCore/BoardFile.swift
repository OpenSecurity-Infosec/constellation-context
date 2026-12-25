import Foundation

public enum BoardFileError: Error, Equatable {
    /// More than `BoardFile.maximumBytes`, on disk or once unpacked.
    case tooLarge
    /// Nested too deeply or holding too many values.
    case tooComplex
    /// More than `BoardFile.maximumShapes`.
    case tooManyShapes
    case malformedJSON(offset: Int)
    /// Markdown without an Excalidraw drawing block in it.
    case noDrawingBlock
    /// The `compressed-json` block cannot be unpacked.
    case damagedCompressedDrawing
    /// JSON, but not an Excalidraw drawing.
    case notADrawing(String)
    /// A shape that is too far away or too big to draw.
    case shapeOutOfRange(element: Int)
    /// An edit or a message has a number that JSON cannot hold, such as infinity.
    case unwritableNumber
    /// A shape to send has the same key twice.
    case repeatedKey
}

/// For people. No part of the board, and no file name, is in here.
extension BoardFileError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .tooLarge: "This whiteboard is too large. The limit is \(BoardFile.maximumBytes / 1_000_000) MB."
        case .tooComplex: "This whiteboard is too complex to open or save."
        case .tooManyShapes: "This whiteboard has too many shapes. The limit is \(BoardFile.maximumShapes)."
        case .malformedJSON: "This whiteboard is damaged and cannot be read."
        case .noDrawingBlock: "This note has no Excalidraw drawing in it."
        case .damagedCompressedDrawing: "The drawing in this note is damaged and cannot be unpacked."
        case .notADrawing: "This is not an Excalidraw drawing."
        case .shapeOutOfRange: "A shape on this whiteboard is too large or too far away."
        case .unwritableNumber: "A shape on this whiteboard has a number that cannot be saved."
        case .repeatedKey: "A shape on this whiteboard has the same property twice."
        }
    }
}

/// One whiteboard file: `Name.excalidraw`, or Obsidian's `Name.excalidraw.md`.
///
/// Change `board`, then write `encoded()`. The file keeps the kind it was
/// opened as. Everything the edit did not touch keeps its value, its order and
/// its digits, and a file with no edits comes back byte for byte. This type
/// never reads or writes the disk.
///
/// The board in memory has its ids and indexes repaired: every shape has an id
/// of its own, and an `index` that follows the order of the array (see
/// `BoardOrder` and `renamedShapes`). A save after an edit writes the repairs.
///
/// Rules for editors, and for people who share a board:
/// - Delete a shape by setting `isDeleted`, and leave it in the array. A shape
///   taken out of the array comes back with the next merge.
/// - Raise `version` and pick a new `versionNonce` on every shape you change,
///   or a merge will not see the change. After adding or reordering shapes call
///   `updateIndexes()`, and do the same for the shapes it returns.
/// - `merge` joins shapes only. The images in `files` must be sent another way.
/// - An arrow or a text can point at a shape that is deleted or not there, for
///   example when somebody else deleted it. Look the shape up, and draw the
///   arrow or the text without it when it is missing.
/// - Keep positions and sizes within `maximumCoordinate` while editing.
///   `encoded()` and `merge` refuse a board with anything further away.
public struct BoardFile: Sendable {
    public enum Kind: Equatable, Sendable {
        case excalidraw
        case obsidianMarkdown
    }

    /// Check a file's size against this before reading it into memory.
    public static let maximumBytes = 100_000_000
    /// Deleted ones count too. Excalidraw is slow long before this many.
    public static let maximumShapes = 100_000
    /// Excalidraw itself stops drawing long before this many pixels.
    public static let maximumCoordinate = 1e7

    public var kind: Kind { container == nil ? .excalidraw : .obsidianMarkdown }
    public var board: BoardDocument { didSet { mayBeEdited = true } }
    /// Not found out by comparing: Swift takes two ways to write `é` for one.
    private var mayBeEdited = false
    /// The new ids of shapes that had the id of an earlier shape, or none, when
    /// the file was opened. Everything that names a shape by id still means the
    /// earlier one; see `shapesWithUnclearReferences`.
    public let renamedShapes: [String]
    /// Shapes that name an id which more than one shape had when the file was
    /// opened: in `frameId`, `containerId`, `boundElements`, or an arrow's
    /// bindings. They now mean the first shape with that id, and may have been
    /// meant for another. (`groupIds` name groups, not shapes.)
    public let shapesWithUnclearReferences: [String]
    /// Shapes in the file with a field of the wrong type, such as a word for a
    /// position. They are `.unknown` in `board`, so they are not drawn, and are
    /// saved as they were, apart from a repaired `id` or `index`.
    public private(set) var unreadableShapes: [String]

    private let container: ObsidianDrawing?
    private let layout: Layout
    private let wordsInFile: [ExactText: ExactText]
    private var source: Data
    /// What `source` holds, with repaired ids and indexes.
    private var root: LosslessJSON
    /// `board` as it was read from `root`.
    private var opened: BoardDocument

    public init(_ data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw BoardFileError.tooLarge }
        let bytes = [UInt8](data)
        container = Self.isJSON(bytes) ? nil : try ObsidianDrawing(bytes)
        let json = try container?.json() ?? bytes
        layout = Layout(json)
        let written = try LosslessJSON(parsing: Array(json[layout.body]))
        // Before the repair, so that a file with a broken shape is refused.
        opened = try Self.board(from: written)
        root = Self.repaired(written)
        let ids = (root["elements"]?.arrayValue ?? []).map { $0["id"]?.stringValue ?? "" }
        renamedShapes = zip(ids, written["elements"]?.arrayValue ?? [])
            .filter { id, shape in shape["id"]?.stringValue.map(ExactText.init) != ExactText(id) }.map(\.0)
        let shapes = root["elements"]?.arrayValue ?? []
        var seen: Set<ExactText> = []
        let repeated = Set((written["elements"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
            .filter { !$0.isEmpty }.map(ExactText.init).filter { !seen.insert($0).inserted })
        shapesWithUnclearReferences = zip(ids, shapes)
            .filter { !repeated.isDisjoint(with: BoardOrder.references(in: $1)) }.map(\.0)
        unreadableShapes = Self.unreadable(shapes)
        if root != written { opened = try Self.board(from: root) }
        source = data
        board = opened
        wordsInFile = Self.words(opened)
    }

    /// The bytes to save. Throws when this type could not open them again.
    public func encoded() throws -> Data {
        let next = try currentRoot()
        if next == root { return source }
        _ = try Self.board(from: next)
        return try bytes(for: next)
    }

    /// Text shapes whose words changed since the file was opened, or that were
    /// added, here or by a merge. Obsidian's plugin reads words from the
    /// `## Text Elements` list in the Markdown, which `encoded()` leaves alone,
    /// and may put the old words back. Always empty for `.excalidraw`.
    public var textMissingFromMarkdown: [String] {
        guard container != nil else { return [] }
        return Self.words(board).filter { wordsInFile[$0.key] != $0.value }.map(\.key.text).sorted()
    }

    /// Makes every shape's `index` follow the order of `board.elements`, and
    /// changes as few as it can. Returns the ids of the shapes that got another
    /// index, which need a new `version` for other people to see it.
    @discardableResult
    public mutating func updateIndexes() -> [String] {
        let indexes = BoardOrder.indexes(for: board.elements.map { ($0.id, $0.index) })
        var changed: [String] = []
        for position in board.elements.indices where board.elements[position].index != indexes[position] {
            board.elements[position].index = indexes[position]
            changed.append(board.elements[position].id)
        }
        return changed
    }

    // MARK: - Sharing

    /// Every shape, deleted ones too, as it would be saved. This is what to
    /// send to other people on the same board, with `data(for:)`.
    public func elements() throws -> [LosslessJSON] {
        try currentRoot()["elements"]?.arrayValue ?? []
    }

    /// Shapes as a message to send: a JSON list.
    public static func data(for shapes: [LosslessJSON]) throws -> Data {
        guard shapes.count <= maximumShapes else { throw BoardFileError.tooManyShapes }
        let list = LosslessJSON.array(shapes)
        var values = 0
        try list.checkReadable(values: &values)
        let bytes = list.encoded()
        guard bytes.count <= maximumBytes else { throw BoardFileError.tooLarge }
        return Data(bytes)
    }

    /// Reads a message that `data(for:)` made. It has the same limits as a
    /// file. Each shape is checked later, by `merge`.
    public static func shapes(from data: Data) throws -> [LosslessJSON] {
        guard data.count <= maximumBytes else { throw BoardFileError.tooLarge }
        guard let shapes = try LosslessJSON(parsing: [UInt8](data), maximumItems: maximumShapes).arrayValue else {
            throw BoardFileError.notADrawing("The message is not a list of shapes.")
        }
        return shapes
    }

    /// Takes in shapes from someone else. See `BoardMerge` for the rule.
    ///
    /// Returns the ids of the shapes it left out: ones with no type, a field of
    /// the wrong type, no usable index, or something `encoded()` would refuse. A shape without an id is
    /// left out as an empty string. When it throws, the board is as it was.
    @discardableResult
    public mutating func merge(_ incoming: [LosslessJSON]) throws -> [String] {
        try merge(incoming, keepingUnreadable: false)
    }

    /// Takes in all of another copy of this board. Unlike shapes from a message,
    /// those that this version cannot read are kept as they are: they were in a
    /// file that opened. The same rule decides between two copies of one.
    public mutating func join(_ other: BoardFile) throws {
        try merge(other.elements(), keepingUnreadable: true)
        board.files.merge(other.board.files) { mine, _ in mine }
    }

    @discardableResult
    private mutating func merge(_ incoming: [LosslessJSON], keepingUnreadable: Bool) throws -> [String] {
        var next = try currentRoot()
        let local = next["elements"]?.arrayValue ?? []
        var skipped: [String] = []
        let usable = incoming.filter { shape in
            if keepingUnreadable || Self.canBeMerged(shape) { return true }
            skipped.append(shape["id"]?.stringValue ?? "")
            return false
        }
        let merged = BoardMerge.merge(local, usable)
        guard merged != local else { return skipped }
        next.set("elements", .array(merged))
        var document = try Self.board(from: next)
        document.id = board.id
        document.title = board.title
        document.createdAt = board.createdAt
        document.modifiedAt = board.modifiedAt
        source = try bytes(for: next)
        root = next
        opened = document
        board = document
        mayBeEdited = false
        unreadableShapes = Self.unreadable(merged)
        return skipped
    }

    private static func canBeMerged(_ shape: LosslessJSON) -> Bool {
        guard let id = shape["id"]?.stringValue, !id.isEmpty,
              let index = shape["index"]?.stringValue, FractionalIndex.isValid(index),
              case .object(let fields) = shape.jsonValue, ShapeFields.areReadable(.object(fields)),
              let element = try? ExcalidrawCodec.decodeElement(fields)
        else { return false }
        var values = 0
        // Two levels down, as in a file.
        return isInRange(element) && (try? shape.checkReadable(depth: 2, values: &values)) != nil
    }

    // MARK: - Private

    private static func unreadable(_ shapes: [LosslessJSON]) -> [String] {
        shapes.filter { !ShapeFields.areReadable($0.jsonValue) }.map { $0["id"]?.stringValue ?? "" }
    }

    /// Markdown can start with `[[a link]]` or `{{a template}}`.
    private static func isJSON(_ bytes: [UInt8]) -> Bool {
        let start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        let text = bytes[start...].lazy.filter { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }.prefix(2)
        return text.first == UInt8(ascii: "{") && [nil, UInt8(ascii: "\""), UInt8(ascii: "}")].contains(text.dropFirst().first)
    }

    private static func words(_ board: BoardDocument) -> [ExactText: ExactText] {
        var result: [ExactText: ExactText] = [:]
        for case .text(let text) in board.elements where !text.isDeleted {
            result[ExactText(text.id)] = ExactText(text.originalText ?? text.text)
        }
        return result
    }

    private static func repaired(_ root: LosslessJSON) -> LosslessJSON {
        var root = root
        root.set("elements", root["elements"].map { .array(BoardOrder.repaired($0.arrayValue ?? [])) })
        return root
    }

    /// `root` with the edits in `board`. Equal to `root` when there are none.
    private func currentRoot() throws -> LosslessJSON {
        let edited = !mayBeEdited ? root : try root.applying(
            from: .object(ExcalidrawCodec.encodeJSONObject(opened)),
            to: .object(ExcalidrawCodec.encodeJSONObject(board))
        )
        return Self.repaired(edited)
    }

    private func bytes(for root: LosslessJSON) throws -> Data {
        var values = 0
        try root.checkReadable(values: &values)
        let json = layout.write(root)
        // For a packed drawing this is the size once it is unpacked.
        guard json.count <= Self.maximumBytes else { throw BoardFileError.tooLarge }
        let bytes = try container?.replacing(json: json) ?? json
        guard bytes.count <= Self.maximumBytes else { throw BoardFileError.tooLarge }
        return Data(bytes)
    }

    private static func board(from root: LosslessJSON) throws -> BoardDocument {
        guard case .object(let fields) = root.jsonValue else {
            throw BoardFileError.notADrawing("The file is not a JSON object.")
        }
        guard fields["type"]?.stringValue == "excalidraw" else {
            throw BoardFileError.notADrawing("The type is not excalidraw.")
        }
        guard fields["elements"]?.arrayValue?.count ?? 0 <= maximumShapes else { throw BoardFileError.tooManyShapes }
        var document: BoardDocument
        do {
            document = try ExcalidrawCodec.decode(root: fields)
        } catch let error as ExcalidrawCodecError {
            throw BoardFileError.notADrawing(error.errorDescription ?? "")
        }
        // The codec makes up a value for a field it cannot read.
        for (position, shape) in (fields["elements"]?.arrayValue ?? []).enumerated() {
            if case .object(let raw) = shape, !ShapeFields.areReadable(shape) {
                document.elements[position] = .unknown(UnknownElement(raw: raw))
            }
        }
        if let index = document.elements.firstIndex(where: { !isInRange($0) }) {
            throw BoardFileError.shapeOutOfRange(element: index)
        }
        return document
    }

    /// Drawing code turns sizes into step counts. A size like 1e300 would stop
    /// the app or never finish.
    static func isInRange(_ element: CanvasElement) -> Bool {
        var numbers = [element.x, element.y, element.width, element.height, element.angle, element.strokeWidth]
        switch element {
        case .stroke(let stroke): numbers += stroke.points.flatMap { [$0.x, $0.y] }
        case .shape(let shape): numbers += shape.points.flatMap { [$0.x, $0.y] }
        case .arrow(let arrow): numbers += arrow.points.flatMap { [$0.x, $0.y] }
        case .text(let text): numbers += [text.fontSize, text.lineHeight ?? 0]
        default: break
        }
        return numbers.allSatisfy { abs($0) <= maximumCoordinate }
    }
}

/// How the JSON was laid out: what surrounds it, and how it is indented.
private struct Layout: Sendable {
    let body: Range<Int>
    private let before: [UInt8]
    private let after: [UInt8]
    private let indent: String
    private let newLine: String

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
        var sawReturn = false
        var spaces: [UInt8] = []
        while cursor < end, isSpace(json[cursor]) {
            if json[cursor] == 0x0A {
                sawNewLine = true
                spaces = []
            } else if json[cursor] == 0x0D {
                sawReturn = true
            } else {
                spaces.append(json[cursor])
            }
            cursor += 1
        }
        indent = sawNewLine ? String(decoding: spaces, as: UTF8.self) : ""
        newLine = sawReturn ? "\r\n" : "\n"
    }

    func write(_ root: LosslessJSON) -> [UInt8] {
        before + root.encoded(indent: indent, newLine: newLine) + after
    }
}
