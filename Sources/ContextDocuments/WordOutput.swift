import ContextDomain
import Foundation

enum WordNoteKind: String, CaseIterable {
    case footnote, endnote
    var title: String { self == .footnote ? "Footnote" : "Endnote" }
}

enum WordMarginKind: String, CaseIterable {
    case header, footer
    var title: String { self == .header ? "Header" : "Footer" }
}

/// Everything read from one Word file so far, counted in bytes as it grows.
final class WordOutput {
    /// What the file must say about itself when something is missing.
    enum Notice: String, CaseIterable {
        case notRead = "[Not read: this Word file also holds something Context can't read, such as a chart, an embedded file or a missing part.]"
        case unsure = "[Left out: this Word file has text that Context can't be sure Word shows.]"
    }

    let styles: WordStyles
    let numbering: WordNumbering.Formats
    let hasEvenPages: Bool
    var notices: Set<Notice> = []
    var lists = WordListCounter()
    /// Notes the shown text refers to, numbered in that order.
    private(set) var notes: [WordNoteKind: [String: Int]] = [:]
    /// Relationship ids of the headers and footers that sections show.
    private(set) var margins: [WordMarginKind: [String]] = [:]

    private var passages: [Passage] = []
    private var noteTexts: [Int: String] = [:]
    private var textBytes = 0
    private var section = 0
    private var paragraph = 0
    private var table = 0

    init(styles: WordStyles, numbering: WordNumbering.Formats, hasEvenPages: Bool) {
        self.styles = styles
        self.numbering = numbering
        self.hasEvenPages = hasEvenPages
    }

    /// Call before keeping any text, wherever it is kept.
    func charge(_ text: String) throws {
        textBytes += text.utf8.count
        guard textBytes <= WordReader.largestText else { throw DocumentError.tooLarge(limit: WordReader.largestText) }
    }

    /// The number the note gets, in order of first mention.
    func number(of kind: WordNoteKind, id: String) -> Int {
        if let number = notes[kind]?[id] { return number }
        let number = (notes[kind]?.count ?? 0) + 1
        notes[kind, default: [:]][id] = number
        return number
    }

    func show(_ kind: WordMarginKind, id: String) {
        if marginsSeen.insert("\(kind.rawValue) \(id)").inserted { margins[kind, default: []].append(id) }
    }
    private var marginsSeen: Set<String> = []

    // MARK: - Passages. A place says where, and never quotes the file: it
    // goes to an AI even when the passage it would quote is left out.

    private var sectionPlace: String { section > 0 ? "Section \(section), " : "" }

    func addHeading(_ text: String) {
        section += 1
        paragraph = 0
        table = 0
        add(text, place: "Section \(section), heading")
    }

    func addParagraph(_ text: String) {
        paragraph += 1
        add(text, place: section > 0 ? "\(sectionPlace)paragraph \(paragraph)" : "Paragraph \(paragraph)")
    }

    func newTable() -> Int {
        table += 1
        return table
    }

    func addRow(_ text: String, table: Int, row: Int, isHeader: Bool) {
        add(text, place: "\(section > 0 ? "\(sectionPlace)table" : "Table") \(table), row \(row)\(isHeader ? " (header)" : "")")
    }

    func add(_ text: String, place: String) {
        passages.append(Passage(id: Passage.id("w", 1, passages.count + 1), text: text, place: place))
    }

    func addToNote(_ number: Int, _ text: String) {
        if noteTexts[number] == nil { noteTexts[number] = text } else { noteTexts[number]? += "\n" + text }
    }

    /// Each note once, in the order the text mentions them.
    func finishNotes(_ kind: WordNoteKind) {
        for number in 1...max(1, notes[kind]?.count ?? 0) {
            if let text = noteTexts[number] {
                add("[\(kind.rawValue) \(number)] \(text)", place: "\(kind.title) \(number)")
            }
        }
        noteTexts = [:]
    }

    func finish() -> [Passage] {
        for (index, notice) in Notice.allCases.filter({ notices.contains($0) }).enumerated() {
            passages.append(Passage(id: Passage.id("n", 1, index + 1), text: notice.rawValue, place: "About this file"))
        }
        return passages
    }
}
