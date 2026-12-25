import Foundation

/// Names for VoiceOver, from the words on the board.
extension BoardEditor {
    public func accessibilityName(of id: String) -> String {
        guard let element = element(id: id) else { return "Shape" }
        let label = words(on: id)
        switch element {
        case .text: return label ?? "Text"
        case .shape, .frame, .image:
            return label.map { "\(kindName(element)), \($0)" } ?? kindName(element)
        case .arrow(let arrow):
            var name = "Arrow"
            if let start = arrow.startBinding.flatMap({ shortName(of: $0.elementId) }) { name += " from \(start)" }
            if let end = arrow.endBinding.flatMap({ shortName(of: $0.elementId) }) { name += " to \(end)" }
            return label.map { "\(name), \($0)" } ?? name
        case .stroke: return "Drawing"
        case .unknown: return "Shape"
        }
    }

    private func shortName(of id: String) -> String? {
        guard let element = element(id: id), !element.isDeleted else { return nil }
        return words(on: id) ?? kindName(element)
    }

    /// The first words of a text, of a shape's label, or of a frame's name.
    private func words(on id: String) -> String? {
        let words: String?
        if let element = element(id: id), case .frame(let frame) = element {
            words = frame.name
        } else {
            let text = element(id: id)?.asText ?? label(of: id)
            words = text.map { $0.originalText ?? $0.text }
        }
        let line = (words ?? "").components(separatedBy: "\n").first { !BoardText.isBlank($0) } ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        return trimmed.count <= 40 ? trimmed : trimmed.prefix(40).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func kindName(_ element: CanvasElement) -> String {
        switch element {
        case .shape(let shape): return shape.shapeKind.rawValue.capitalized
        case .arrow: return "Arrow"
        case .stroke: return "Drawing"
        case .text: return "Text"
        case .image: return "Image"
        case .frame: return "Frame"
        case .unknown: return "Shape"
        }
    }
}
