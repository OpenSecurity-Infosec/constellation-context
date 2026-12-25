import CryptoKit
import Foundation

/// One piece of text an AI could read.
///
/// `id` must be the same every time the unchanged file is read, because the
/// person's "leave this out" marks are saved as ids. Number by position in
/// the file; never use a random or time-based value.
public struct Passage: Identifiable, Codable, Sendable, Equatable {
    /// "p3#2" is page 3, second passage. Build it with `id(_:_:_:)`.
    public let id: String
    public let text: String
    /// Shown to the person, such as "Page 3" or "Lines 4–9".
    public let place: String
    /// Where the words sit on the page or picture. Needed to paint them over
    /// when the person leaves the passage out. Empty when there is no picture.
    public let areas: [PassageArea]

    public init(id: String, text: String, place: String, areas: [PassageArea] = []) {
        self.id = id
        self.text = text
        self.place = place
        self.areas = areas
    }

    /// `id("p", 3, 2)` is "p3#2". Both numbers count from 1.
    public static func id(_ part: Character, _ partNumber: Int, _ number: Int) -> String {
        "\(part)\(partNumber)#\(number)"
    }

    /// What to save when the person leaves this out: the id and a short hash
    /// of the words, "p3#2.9f3a1c2e55d0". An id is only a position. If a
    /// newer macOS finds other words in the same place, the hash shows it.
    public var mark: String { "\(id).\(wordsHash)" }

    var wordsHash: String {
        SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Vision found the words, so they depend on the version of macOS.
    /// Readers use the part letters "i" and "r" for these and no others.
    var isRecognized: Bool { id.hasPrefix("i") || id.hasPrefix("r") }

    /// Letters, digits and `# . _ -` only, so an id survives front matter.
    /// `CompanionStore` in ContextVault applies the same rule.
    static func isValid(id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [35, 45, 46, 95].contains($0)
        }
    }
}

/// A rectangle on one page, as fractions of its width and height (0 to 1)
/// measured from the top left as the page is shown. An image is page 1.
public struct PassageArea: Codable, Sendable, Equatable {
    public let page: Int
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(page: Int, x: Double, y: Double, width: Double, height: Double) {
        self.page = page
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// On the page and not empty. A sum may round to a hair over 1.
    var isValid: Bool {
        page >= 1 && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1.000_001 && y + height <= 1.000_001
    }
}

/// The passages a person chose to keep from the AI, and the version of the
/// file they were looking at. Comes from the file's companion note.
public struct LeaveOut: Sendable, Equatable {
    /// Each is a `Passage.mark`, or a bare id from before marks had a hash.
    public let ids: Set<String>
    public let sourceHash: String

    public init(ids: some Sequence<String>, sourceHash: String) {
        self.ids = Set(ids)
        self.sourceHash = sourceHash
    }

    /// Only for a file whose companion was looked for and does not exist.
    public static let nothing = LeaveOut(ids: [], sourceHash: "")

    /// For showing marks to the person.
    public func leavesOut(_ passage: Passage) -> Bool { ids.contains(passage.id) || ids.contains(passage.mark) }

    /// The one place marks are applied. Refuses instead of guessing: a mark
    /// that can't be matched must never let the marked words through.
    func split(_ passages: [Passage], fileHash: String) throws -> (kept: [Passage], left: [Passage]) {
        guard !ids.isEmpty else { return (passages, []) }
        guard sourceHash == fileHash else { throw DocumentError.changedSinceMarked }
        let byID = Dictionary(passages.map { ($0.id, $0) }) { first, _ in first }
        var left: Set<String> = []
        for mark in ids {
            // An id may hold a dot itself, so look for the whole mark first.
            if let passage = byID[mark], !passage.isRecognized {
                left.insert(passage.id)
            } else if let dot = mark.lastIndex(of: "."), let passage = byID[String(mark[..<dot])], passage.mark == mark {
                left.insert(passage.id)
            } else { throw DocumentError.markedPassageMissing }
        }
        return (passages.filter { !left.contains($0.id) }, passages.filter { left.contains($0.id) })
    }
}
