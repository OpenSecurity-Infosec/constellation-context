import Foundation

/// Copies, the clipboard in Excalidraw's own format, and pictures.
extension BoardEditor {
    /// The largest picture one insert will take, in bytes.
    public nonisolated static let maximumImageBytes = 10_000_000
    public nonisolated static let imageSizeRefusal = "That picture is larger than 10 MB, so it was not added."
    /// What all pictures of a board may take as text, so that the file stays
    /// under its limit with room for the shapes.
    static let maximumPictureText = 85_000_000
    static let picturesFullRefusal = "This board has no room for more pictures."
    static let pasteRefusal = "What you copied cannot be pasted on a board."

    /// Shapes with new ids, tied to each other as the originals were and to
    /// nothing else.
    private func copies(of elements: [CanvasElement], by delta: Point2D, keepFrames: Bool) -> [CanvasElement] {
        var ids: [String: String] = [:]
        for element in elements { ids[element.id] = makeID() }
        var groups: [String: String] = [:]
        return elements.map { element in
            var copy = element
            copy.id = ids[element.id] ?? makeID()
            copy.moveBy(delta)
            copy.version = 1
            copy.index = nil
            copy.groupIds = element.groupIds.map { group in
                let new = groups[group] ?? makeID()
                groups[group] = new
                return new
            }
            copy.frameId = element.frameId.flatMap { ids[$0] ?? (keepFrames ? $0 : nil) }
            let links = element.boundElements?.compactMap { link in ids[link.id].map { BoundElementRef(id: $0, type: link.type) } }
            copy.boundElements = links?.isEmpty == false ? links : nil
            switch copy {
            case .arrow(var arrow):
                func held(_ binding: ArrowBinding?) -> ArrowBinding? {
                    guard var binding, let id = ids[binding.elementId] else { return nil }
                    binding.elementId = id
                    return binding
                }
                arrow.startBinding = held(arrow.startBinding)
                arrow.endBinding = held(arrow.endBinding)
                copy = .arrow(arrow)
            case .text(var text):
                text.containerId = text.containerId.flatMap { ids[$0] }
                copy = .text(text)
            default: break
            }
            return copy
        }
    }

    /// The selection with labels, and with what is in a selected frame.
    private var copied: [CanvasElement] {
        let scene = scene
        var ids = Set(selection)
        for id in selection where scene[id]?.kind == .frame { ids.formUnion(scene.framed[id] ?? []) }
        ids.formUnion(ids.compactMap { scene.labels[$0] })
        return scene.ordered(ids).compactMap { scene[$0] }
    }

    private func add(_ shapes: [CanvasElement], pictures: [String: ExcalidrawEmbeddedFile] = [:]) -> EditOutcome {
        guard !shapes.isEmpty else { return EditOutcome() }
        var outcome = commit([:], adding: shapes, pictures: pictures)
        if !outcome.changedIDs.isEmpty { select(Set(shapes.map(\.id)), &outcome) }
        return outcome
    }

    @discardableResult
    public func duplicateSelection() -> EditOutcome {
        add(copies(of: copied, by: Point2D(x: 16, y: 16), keepFrames: true))
    }

    /// The selection as Excalidraw writes it to the clipboard: one JSON object
    /// with the shapes as they would be saved, and the pictures they show.
    public func copyPayload() -> Data? {
        let shapes = copied
        let ids = Set(shapes.map(\.id))
        guard !ids.isEmpty, let saved = try? file.elements() else { return nil }
        let pictures = Set(shapes.compactMap { if case .image(let image) = $0 { image.fileId } else { nil } })
        let files = ExcalidrawCodec.encodeJSONObject(file.board)["files"]?.objectValue ?? [:]
        guard let files = try? LosslessJSON(.object(files.filter { pictures.contains($0.key) })) else { return nil }
        return Data(LosslessJSON.object([
            .init(key: "type", value: .string("excalidraw")),
            .init(key: "version", value: .number("2")),
            .init(key: "source", value: .string("https://excalidraw.com")),
            .init(key: "elements", value: .array(saved.filter { ids.contains($0["id"]?.stringValue ?? "") })),
            .init(key: "files", value: files),
        ]).encoded())
    }

    /// Pastes shapes that Excalidraw or Context copied. They land where they
    /// were, a little to the side, or in the middle when that is out of sight.
    /// Answers nothing for anything else.
    @discardableResult
    public func pastePayload(_ data: Data) -> EditOutcome {
        var outcome = EditOutcome()
        guard data.count <= BoardFile.maximumBytes, let root = try? LosslessJSON(parsing: [UInt8](data)),
              let type = root["type"]?.stringValue,
              ["excalidraw", "excalidraw/clipboard", "excalidraw-api/clipboard"].contains(type),
              let shapes = root["elements"], shapes.arrayValue?.isEmpty == false else { return outcome }
        let whole = LosslessJSON.object([
            .init(key: "type", value: .string("excalidraw")),
            .init(key: "version", value: .number("2")),
            .init(key: "elements", value: shapes),
            .init(key: "appState", value: .object([])),
            .init(key: "files", value: root["files"] ?? .object([])),
        ])
        guard let source = try? BoardFile(Data(whole.encoded())) else {
            outcome.refusal = Self.pasteRefusal
            return outcome
        }
        let unreadable = Set(source.unreadableShapes)
        let elements = source.board.elements.filter { !$0.isDeleted && !unreadable.contains($0.id) }
        guard let first = elements.first else { return outcome }
        let box = elements.dropFirst().reduce(BoardGeometry.bounds(of: first)) { Self.union($0, BoardGeometry.bounds(of: $1)) }
        let seen = camera.visibleWorldRect(screenSize: viewportSize)
        let delta = seen.contains(box.center) ? Point2D(x: 16, y: 16) : seen.center - box.center
        let pictures = source.board.files.filter { file.board.files[$0.key] == nil }
        guard hasRoom(for: pictures) else {
            outcome.refusal = Self.picturesFullRefusal
            return outcome
        }
        return add(copies(of: elements, by: delta, keepFrames: false), pictures: pictures)
    }

    private func hasRoom(for pictures: [String: ExcalidrawEmbeddedFile]) -> Bool {
        let all = [file.board.files, pictures].joined()
        return all.reduce(0) { $0 + $1.value.dataURL.utf8.count } <= Self.maximumPictureText
    }

    /// Inserts a picture with its middle at a board point, its bytes in `files`
    /// the Excalidraw way. The app has already checked that it is a picture
    /// Excalidraw can show.
    @discardableResult
    public func insertImage(data: Data, mimeType: String, naturalWidth: Double, naturalHeight: Double, at point: Point2D) -> EditOutcome {
        var outcome = EditOutcome()
        guard data.count <= Self.maximumImageBytes else {
            outcome.refusal = Self.imageSizeRefusal
            return outcome
        }
        guard naturalWidth > 0, naturalHeight > 0, point.x.isFinite, point.y.isFinite else { return outcome }
        let scale = min(1, 512 / max(naturalWidth, naturalHeight))
        let size = Point2D(x: max(naturalWidth * scale, 1), y: max(naturalHeight * scale, 1))
        let picture = ExcalidrawEmbeddedFile(
            id: makeID(), mimeType: mimeType, dataURL: "data:\(mimeType);base64,\(data.base64EncodedString())", created: now())
        guard hasRoom(for: [picture.id: picture]) else {
            outcome.refusal = Self.picturesFullRefusal
            return outcome
        }
        var element = CanvasElement.image(ImageElement(
            id: makeID(), x: point.x - size.x / 2, y: point.y - size.y / 2, width: size.x, height: size.y, seed: makeSeed(),
            fileId: picture.id, mimeType: mimeType, naturalWidth: naturalWidth, naturalHeight: naturalHeight))
        element.frameId = BoardTransform.frame(for: element, in: scene)
        return add([element], pictures: [picture.id: picture])
    }
}
