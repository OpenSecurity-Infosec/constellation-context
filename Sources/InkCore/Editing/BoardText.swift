import Foundation

/// Sizes and line breaks of text, by the rules of Excalidraw 0.18
/// (`packages/excalidraw/element/textElement.ts`).
///
/// Excalidraw cuts off whatever is wider than the width in the file. Its fonts
/// are not on the Mac, so the letters it is likely to use come from a table and
/// everything else is guessed on the wide side, with a margin on top. Exact
/// widths would need the fonts themselves.
enum BoardText {
    static let margin = 1.04
    static let padding = 5.0
    /// Excalifont, what Excalidraw gives a new text.
    static let newTextFont = 5

    static func font(of text: TextElement) -> Int {
        if let font = text.excalidrawFontFamily { return font }
        switch text.fontFamily {
        case .handDrawn: return 1
        case .normal: return 2
        case .code: return 3
        }
    }

    static func lineHeight(of text: TextElement) -> Double { text.fontSize * (text.lineHeight ?? 1.25) }

    static func width(_ line: String, font: Int, size: Double) -> Double {
        // A font that is not in the table is measured with the widest that is.
        let table = TextWidths.table[font]
        let widths = table ?? TextWidths.table[6] ?? []
        var sum = 0
        var guessed = 0
        for character in line {
            if let ascii = character.asciiValue, ascii >= 32, Int(ascii) - 32 < widths.count {
                sum += widths[Int(ascii) - 32]
                continue
            }
            guessed += guess(character, widths: widths)
        }
        let margin = table == nil ? 1.15 : margin
        return (Double(sum) * margin + Double(guessed) * 1.15) * size / 1000
    }

    private static func guess(_ character: Character, widths: [Int]) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 0 }
        if scalar.properties.isEmojiPresentation || character.unicodeScalars.contains("\u{FE0F}") { return 1400 }
        let plain = String(character).folding(options: .diacriticInsensitive, locale: nil)
        if plain.count == 1, let ascii = plain.first?.asciiValue, ascii >= 32, Int(ascii) - 32 < widths.count {
            return widths[Int(ascii) - 32]
        }
        return scalar.value < 0x1100 ? 850 : 1000
    }

    /// The text as Excalidraw keeps it.
    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "        ")
    }

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Breaks lines between words, and inside a word only when it is wider than
    /// a whole line.
    static func wrapped(_ text: String, to width: Double, font: Int, size: Double) -> String {
        func measure(_ line: String) -> Double { Self.width(line, font: font, size: size) }
        func trimmed(_ line: String) -> String {
            var line = line[...]
            while line.last == " " { line.removeLast() }
            return String(line)
        }
        var result: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            guard measure(paragraph) > width else {
                result.append(paragraph)
                continue
            }
            var line = ""
            for piece in pieces(of: paragraph) {
                if measure(trimmed(line + piece)) <= width {
                    line += piece
                    continue
                }
                if !isBlank(line) { result.append(trimmed(line)) }
                line = ""
                if isBlank(piece) { continue }
                guard measure(trimmed(piece)) > width else {
                    line = piece
                    continue
                }
                for character in piece {
                    if !line.isEmpty, measure(line + String(character)) > width {
                        result.append(line)
                        line = ""
                    }
                    line.append(character)
                }
            }
            if !isBlank(line) { result.append(trimmed(line)) }
        }
        return result.joined(separator: "\n")
    }

    /// Words, the spaces between them, and single characters of scripts that
    /// break anywhere. A hyphen stays with the word before it.
    private static func pieces(of line: String) -> [String] {
        var pieces: [String] = []
        var word = ""
        func close() {
            if !word.isEmpty { pieces.append(word) }
            word = ""
        }
        for character in line {
            let value = character.unicodeScalars.first?.value ?? 0
            if character == " " || (0x2E80...0xD7AF).contains(value) || (0xF900...0xFAFF).contains(value) {
                close()
                pieces.append(String(character))
            } else {
                word.append(character)
                if character == "-" { close() }
            }
        }
        close()
        return pieces
    }

    // MARK: - Labels

    static func canHoldLabel(_ element: CanvasElement) -> Bool {
        switch element {
        case .shape(let shape): return shape.shapeKind != .line
        case .arrow: return true
        default: return false
        }
    }

    /// The room for words inside a shape, measured from the corner of its box.
    static func room(in container: CanvasElement, fontSize: Double) -> Rect2D {
        let box = BoardGeometry.box(of: container)
        var (x, y) = (padding, padding)
        var (width, height) = (box.width - 2 * padding, box.height - 2 * padding)
        switch container {
        case .arrow:
            width = max(0.7 * box.width, fontSize * 11)
            return Rect2D(x: 0, y: 0, width: width, height: .infinity)
        case .shape(let shape) where shape.shapeKind == .ellipse:
            x += box.width / 2 * (1 - 0.5.squareRoot())
            y += box.height / 2 * (1 - 0.5.squareRoot())
            width = (box.width / 2 * 2.0.squareRoot()).rounded() - 2 * padding
            height = (box.height / 2 * 2.0.squareRoot()).rounded() - 2 * padding
        case .shape(let shape) where shape.shapeKind == .diamond || shape.shapeKind == .triangle:
            x += box.width / 4
            y += box.height / 4
            width = (box.width / 2).rounded() - 2 * padding
            height = (box.height / 2).rounded() - 2 * padding
        default: break
        }
        return Rect2D(x: x, y: y, width: max(width, 1), height: max(height, 1))
    }

    /// Gives a text these words and the size they take.
    static func set(_ words: String, on text: inout TextElement, width: Double?) {
        let font = font(of: text)
        let lines = width.map { wrapped(words, to: $0, font: font, size: text.fontSize) } ?? words
        text.text = lines
        text.originalText = lines == words ? nil : words
        let parts = lines.components(separatedBy: "\n")
        text.width = max(parts.map { Self.width($0, font: font, size: text.fontSize) }.max() ?? 0, 1)
        text.height = Double(parts.count) * lineHeight(of: text)
    }

    /// Puts a label in its shape: wrapped, in place, and with the shape made
    /// taller when the words need it, as Excalidraw does.
    static func fit(_ label: inout TextElement, in container: inout CanvasElement) {
        var room = room(in: container, fontSize: label.fontSize)
        set(label.originalText ?? label.text, on: &label, width: room.width)
        if case .shape(let shape) = container, label.height > room.height {
            let needed = label.height + 2 * padding
            let height: Double
            switch shape.shapeKind {
            case .ellipse: height = (needed / 2.0.squareRoot() * 2).rounded(.up)
            case .diamond, .triangle: height = 2 * needed.rounded(.up)
            default: height = needed
            }
            container.height = max(container.height, height)
            room = Self.room(in: container, fontSize: label.fontSize)
        }
        place(&label, in: container, room: room)
    }

    private static func place(_ label: inout TextElement, in container: CanvasElement, room: Rect2D) {
        if let path = BoardGeometry.path(of: container) {
            let middle = middle(of: path)
            label.x = middle.x - label.width / 2
            label.y = middle.y - label.height / 2
            label.angle = 0
            return
        }
        let box = BoardGeometry.box(of: container)
        let spare = Point2D(x: room.width - label.width, y: room.height - label.height)
        let across: Double = label.textAlign == .left ? 0 : label.textAlign == .right ? 1 : 0.5
        let down: Double = label.verticalAlign == .top ? 0 : label.verticalAlign == .bottom ? 1 : 0.5
        let middle = Point2D(x: box.minX + room.x + spare.x * across + label.width / 2,
                             y: box.minY + room.y + spare.y * down + label.height / 2)
        let turned = BoardGeometry.turn(middle, box.center, container.angle)
        label.x = turned.x - label.width / 2
        label.y = turned.y - label.height / 2
        label.angle = container.angle
    }

    /// Where an arrow carries its label: the middle point, or the middle of the
    /// middle part.
    static func middle(of path: [Point2D]) -> Point2D {
        guard let first = path.first else { return .zero }
        if path.count % 2 == 1 { return path[path.count / 2] }
        return path.count < 2 ? first : (path[path.count / 2 - 1] + path[path.count / 2]) / 2
    }
}
