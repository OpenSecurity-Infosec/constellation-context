import Foundation

/// A text being typed. It is not on the board until it is kept.
struct Typing {
    let id: String
    var text: TextElement
    let isNew: Bool
    /// The words the field opened with.
    let opened: String
}

extension BoardEditor {
    /// The shape whose text field is up, if any.
    public var editingTextID: String? { typing?.id }

    /// The words to put in the text field, without the line breaks that were
    /// only made to fit the shape.
    public var editingWords: String { typing?.opened ?? "" }

    /// The shape the text being typed belongs to, if it still has one.
    public var editingContainer: CanvasElement? {
        typing?.text.containerId.flatMap { element(id: $0) }.flatMap { $0.isDeleted ? nil : $0 }
    }

    /// The width the words are wrapped to: that of their shape, or none for a
    /// text that grows with its words.
    public var editingWidth: Double? {
        guard let typing else { return nil }
        let text = draft(of: typing)
        if let container = editingContainer { return BoardText.room(in: container, fontSize: text.fontSize).width }
        return text.extraFields["autoResize"]?.boolValue == false ? text.width : nil
    }

    /// The text being typed, where it belongs now: its shape may have moved.
    func draft(of typing: Typing) -> TextElement {
        var text = scene[typing.id].flatMap { $0.isDeleted ? nil : $0.asText } ?? typing.text
        if typing.isNew, let id = text.containerId, var container = element(id: id), !container.isDeleted {
            BoardText.fit(&text, in: &container)
        }
        return text
    }

    /// Edits the text at a point: the text itself, the label of the shape there,
    /// a new label for a shape that has none, or a new text.
    func beginText(at point: Point2D) -> EditOutcome {
        guard let hit = hitID(at: point) else { return beginNewText(at: point, containerID: nil) }
        return beginTextEditing(hitID: hit, at: point)
    }

    @discardableResult
    public func beginTextEditing(hitID: String, at point: Point2D? = nil) -> EditOutcome {
        guard let hit = scene[hitID], canChange(hit) else { return EditOutcome() }
        guard let text = hit.asText ?? scene.labels[hitID].flatMap({ scene[$0]?.asText }) else {
            let holds = BoardText.canHoldLabel(hit)
            return beginNewText(at: point ?? BoardGeometry.center(of: hit), containerID: holds ? hitID : nil)
        }
        guard canChange(.text(text)) else { return EditOutcome() }
        return open(Typing(id: text.id, text: text, isNew: false, opened: text.originalText ?? text.text))
    }

    @discardableResult
    public func beginNewText(at point: Point2D, containerID: String?) -> EditOutcome {
        let container = containerID.flatMap { scene[$0] }.flatMap { canChange($0) && BoardText.canHoldLabel($0) ? $0 : nil }
        var text = TextElement(
            id: makeID(), seed: makeSeed(), fontSize: 20,
            textAlign: container == nil ? .left : .center, verticalAlign: container == nil ? .top : .middle,
            containerId: container?.id, lineHeight: 1.25)
        text.excalidrawFontFamily = BoardText.newTextFont
        BoardText.set("", on: &text, width: nil)
        text.x = point.x
        text.y = point.y - (container == nil ? text.height / 2 : 0)
        return open(Typing(id: text.id, text: text, isNew: true, opened: ""))
    }

    private func open(_ new: Typing) -> EditOutcome {
        var outcome = EditOutcome()
        guard !isObsidian else {
            outcome.refusal = Self.textEditRefusal
            return outcome
        }
        guard !isInteracting else { return outcome }
        typing = new
        selection = []
        outcome.editingTextID = new.id
        outcome.selectionChanged = true
        return outcome
    }

    /// Keeps a text edit. A text of nothing but spaces vanishes. What somebody
    /// else did to the shape or the text meanwhile stays, but the words typed
    /// here are kept even when they deleted either.
    @discardableResult
    public func commitText(id: String, text words: String) -> EditOutcome {
        guard let typing, typing.id == id else { return EditOutcome() }
        self.typing = nil
        let words = BoardText.normalized(words)
        var outcome = EditOutcome()
        outcome.toolChanged = tool != .select
        tool = .select
        let current = scene[id]
        if BoardText.isBlank(words) {
            guard !typing.isNew, current?.isDeleted == false else { return outcome }
            return merged(commit(deletion(of: [id])), outcome)
        }
        if !typing.isNew, words == typing.opened { return outcome }

        var text = current?.asText ?? typing.text
        text.isDeleted = false
        var container = text.containerId.flatMap { scene[$0] }.flatMap { $0.isDeleted ? nil : $0 }
        if let holder = container, let label = scene.labels[holder.id], label != id { container = nil }
        text.containerId = container?.id
        var changes: [String: CanvasElement] = [:]
        if let before = container {
            var holder = before
            BoardText.set(words, on: &text, width: nil)
            BoardText.fit(&text, in: &holder)
            text.groupIds = before.groupIds
            text.frameId = before.frameId
            changes = BoardTransform(scene: scene, canChange: canChange).replace(before, with: holder)
        } else {
            let isFixed = text.extraFields["autoResize"]?.boolValue == false
            let old = text
            BoardText.set(words, on: &text, width: isFixed ? text.width : nil)
            if isFixed { text.width = old.width }
            text.x += (old.width - text.width) * (text.textAlign == .left ? 0 : text.textAlign == .right ? 1 : 0.5)
            if typing.isNew || current?.isDeleted == true { text.frameId = BoardTransform.frame(for: .text(text), in: scene) }
        }
        if current == nil {
            outcome = merged(commit(changes, adding: [.text(text)]), outcome)
        } else {
            changes[id] = .text(text)
            outcome = merged(commit(changes), outcome)
        }
        select([container?.id ?? id], &outcome)
        return outcome
    }

    private func merged(_ outcome: EditOutcome, _ other: EditOutcome) -> EditOutcome {
        var outcome = outcome
        outcome.toolChanged = other.toolChanged
        return outcome
    }

    /// Gives up a text edit; the board is as it was.
    public func cancelText() {
        typing = nil
        tool = .select
    }
}
