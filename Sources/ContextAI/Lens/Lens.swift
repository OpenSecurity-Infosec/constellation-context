import CryptoKit
import Foundation

/// A lens held over a page: what is under it, shown another way. The page
/// itself never changes.
public struct Lens: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public var name: String
    /// One sentence that says what it shows. For a model, and for VoiceOver.
    public var instruction: String
    /// False for the two that read Context's own records.
    public var needsModel: Bool

    public init(id: String, name: String, instruction: String, needsModel: Bool) {
        (self.id, self.name, self.instruction, self.needsModel) = (id, name, instruction, needsModel)
    }

    public static let client = Lens(
        id: "client", name: "For the client",
        instruction: "Say it in everyday words to the client it is about, who runs a business and knows nothing technical: what it means for them, calmly, and never less serious than it is.",
        needsModel: true)
    public static let source = Lens(
        id: "source", name: "Where it’s from", instruction: "The links that stand behind it, and which AI wrote it.", needsModel: false)
    public static let changed = Lens(
        id: "changed", name: "What changed", instruction: "What an AI changed in it and you kept: old words struck, new ones marked.", needsModel: false)
    public static let risky = Lens(
        id: "risky", name: "Risky",
        instruction: "Find what could cause trouble if it went out as it is: a claim with nothing to prove it, a promise or a date someone could hold the writer to, blame beside a person’s name, something confidential.",
        needsModel: true)

    /// In the order of the bar.
    public static let all = [client, source, changed, risky]

    /// The client may read over the person's shoulder with this one.
    public var isForOthers: Bool { id == Self.client.id }

    /// What an answer is kept under: this lens, these words, this model.
    public func key(_ passage: LensPassage, model: String) -> String {
        SHA256.hash(data: Data("\(id)|\(passage.hash)|\(model)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Some words of a passage as a lens shows them.
public struct LensPiece: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        case plain
        /// Of the page, but not what this lens is about.
        case quiet
        case added, removed
        /// The words a remark is about.
        case marked
        /// Said by the lens and not by the page.
        case remark
    }

    public var text: String
    public var style: Style

    public init(_ text: String, _ style: Style = .plain) { (self.text, self.style) = (text, style) }
}

/// One passage as a lens shows it. A row of a table has a list of pieces for
/// each cell, anything else has one list.
public struct LensReading: Equatable, Sendable {
    public var cells: [[LensPiece]]
    /// The same with less of the page's words, for when it has no room.
    public var short: [[LensPiece]]?
    /// It is all shown or not at all: words that are cut off would say
    /// something else than the page.
    public var isWhole: Bool

    public init(cells: [[LensPiece]], short: [[LensPiece]]? = nil, isWhole: Bool = false) {
        (self.cells, self.short, self.isWhole) = (cells, short, isWhole)
    }

    /// For VoiceOver.
    public var spoken: String {
        cells.map { cell in
            cell.map { piece in
                let words = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return switch piece.style {
                case .removed: words.isEmpty ? "" : "was: \(words),"
                case .added: words.isEmpty ? "" : "now: \(words),"
                default: words
                }
            }.filter { !$0.isEmpty }.joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension LensReading {
    /// The page's words, quiet, with something said about all of them.
    public static func remarked(_ passage: LensPassage, _ why: String) -> LensReading {
        var cells = passage.cells.map { [LensPiece($0.words, .quiet)] }
        if case .row = passage.kind, cells.count > 1 {
            cells[cells.count - 1] = [LensPiece(why, .remark)]
            return LensReading(cells: cells)
        }
        return LensReading(cells: [[LensPiece(why, .remark), LensPiece("   " + passage.words, .quiet)]])
    }

    /// The page's words as they are. For somebody else a cell that is for
    /// oneself is left out, and says so.
    public static func own(_ passage: LensPassage, forOthers: Bool = false) -> LensReading {
        LensReading(cells: passage.cells.enumerated().map { forOthers && passage.selfCells.contains($0) ? [leftOut] : [LensPiece($1.words)] }, isWhole: true)
    }

    static let leftOut = LensPiece("Left out", .quiet)
}
