import ContextDomain
import Foundation

/// Turns one part of a Word file into passages. The document, headers,
/// footers and notes all go through this, so they follow the same rules.
///
/// Only elements named here are followed. Anything else is passed over, and
/// if text was in it the file says so.
struct WordText {
    enum Story: Equatable {
        case body
        case notes(WordNoteKind)
        case margin(WordMarginKind, place: String)

        var root: String {
            switch self {
            case .body: "document"
            case .notes(let kind): kind.rawValue + "s"
            case .margin(let kind, _): kind == .header ? "hdr" : "ftr"
            }
        }
    }

    static func read(_ part: XMLScanner, as story: Story, into output: WordOutput) throws {
        var text = WordText(scanner: part, story: story, output: output)
        try text.run()
    }

    // MARK: - Where we are

    /// One open element.
    private struct Frame {
        let space: XMLSpace
        let name: String
        var visibility: WordVisibility
        /// Inside a tracked deletion, which differs from hidden for fields.
        var isDeleted: Bool
        /// Directly in a run, or in a branch directly in a run.
        var isInRun = false
        /// A paragraph of text drawn in a locked canvas.
        var isDrawnParagraph = false
        /// Its content has begun, so its properties can't change any more.
        var isSettled = false
        /// For `mc:AlternateContent`: a branch was taken.
        var hasBranch = false
        /// The field level a text box or note began at.
        var fieldFloor: Int?

        func matches(_ name: String) -> Bool { space == .word && self.name == name }
    }

    private struct Run {
        var hidesItself: Bool?
        var toggles: Set<String> = []
        var isDoubtful = false
        var style: String?
    }

    private struct Paragraph {
        var text = ""
        var style: WordStyles.Effect
        var isHeading: Bool
        var list: String?
        var level: Int?
        var isMarkDeleted = false
        /// Something in it is not shown, so it may not be there in Word.
        var hasLeftOut = false
        let isInCell: Bool

        init(style: WordStyles.Effect, isInCell: Bool) {
            self.style = style
            self.isInCell = isInCell
            isHeading = style.isHeading
        }
    }

    private struct Table {
        var number: Int?
        var row = 0
        var styleVisibility: WordVisibility
        var cells: [String] = []
        var isHeader = false
        var rowVisibility = WordVisibility.shown
        var isRowDeleted = false
        var cellVisibility = WordVisibility.shown
        var isCellDeleted = false
    }

    /// `begin code separate result end`. Only the result is ever shown.
    private struct Field {
        let isDeleted: Bool
        var code = ""
        var isInResult = false
        var hasNoResult = false
        var isHiding: Bool { !isInResult || hasNoResult }
    }

    private struct Section {
        var margins: [String: String] = [:]
        var hasFirstPage = false
    }

    private var scanner: XMLScanner
    private let story: Story
    private let output: WordOutput
    private var frames: [Frame] = []
    private var runs: [Run] = []
    private var paragraphs: [Paragraph] = []
    private var tables: [Table] = []
    private var cells: [[String]] = []
    private var fields: [Field] = []
    private var hidingFields = 0
    private var section = Section()
    /// A section without its own header takes the one before it.
    private var margins: [String: String] = [:]
    private var note: Int?
    private var notesSeen: Set<String> = []

    private init(scanner: XMLScanner, story: Story, output: WordOutput) {
        self.scanner = scanner
        self.story = story
        self.output = output
    }

    private mutating func run() throws {
        while let event = try scanner.next() {
            switch event {
            case .start(let tag): try start(tag)
            case .end: try end()
            // The words of `w:t` are read when it opens. Nothing else has any.
            case .text: break
            }
        }
        if hidingFields > 0 { output.notices.insert(.unsure) }
    }

    // MARK: - Elements

    /// Elements to follow. Each is handled in `open` or `close`, or only
    /// wraps others.
    private static let followed: Set<String> = [
        "document", "body", "hdr", "ftr", "footnotes", "endnotes", "footnote", "endnote",
        "p", "r", "tbl", "tr", "tc", "pPr", "rPr", "tblPr", "trPr", "tcPr", "numPr", "sectPr",
        "ins", "del", "moveFrom", "moveTo", "sdt", "sdtContent", "smartTag", "customXml",
        "hyperlink", "fldSimple", "dir", "bdo", "ruby", "rt", "rubyBase",
        "drawing", "pict", "object", "txbxContent",
    ]

    /// May come before an element's properties without being its content.
    private static let quiet: Set<String> = [
        "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd", "proofErr", "permStart", "permEnd",
        "tblPrEx", "tblGrid", "lastRenderedPageBreak",
    ]

    private static let settings: Set<String> = ["pPr", "rPr", "tblPr", "trPr", "tcPr", "numPr", "sectPr"]
    private static let hiding: Set<String> = [
        "vanish", "specVanish", "rStyle", "pStyle", "tblStyle", "rPr", "del", "moveFrom", "hidden",
        "cellDel", "cellMerge", "vMerge", "hMerge",
    ]
    private static let properties = ["p": "pPr", "r": "rPr", "tbl": "tblPr", "tr": "trPr", "tc": "tcPr"]

    private mutating func start(_ tag: Tag) throws {
        guard let parent = frames.last else {
            guard tag.space == .word, tag.name == story.root else { throw DocumentError.unreadable }
            frames.append(Frame(space: .word, name: tag.name, visibility: .shown, isDeleted: false))
            return
        }
        try settle(before: tag)
        var frame = Frame(
            space: tag.space, name: tag.name, visibility: frames[frames.count - 1].visibility,
            isDeleted: frames[frames.count - 1].isDeleted)
        frame.isInRun = tag.space == .compatibility && parent.isInRun

        // Properties are read only where they belong. One that hides text
        // but is tucked into something else can't be passed over quietly.
        if parent.space == .word, Self.settings.contains(parent.name), tag.space != .word {
            return try skip(.unsure, refusing: Self.hiding)
        }
        if parent.space == .compatibility, tag.space == .word, Self.settings.contains(tag.name) {
            throw DocumentError.unreadable
        }

        switch tag.space {
        case .word:
            guard Self.followed.contains(tag.name) else { return try leaf(tag, parent) }
            try open(tag, parent, &frame)
        case .math:
            if tag.name == "r" {
                frame.isInRun = true
                runs.append(Run())
            } else if tag.name == "t" {
                return try leaf(tag, parent)
            } else if tag.name == "phant" {
                // A phantom only takes up room, unless it says it is shown.
                hide(&frame, .unsure)
            } else if tag.name == "show", parent.name == "phantPr" {
                if let value = try scanner.value(.math, "val", of: tag), ["1", "on", "true"].contains(value) {
                    showPhantom()
                }
            }
        case .drawing:
            if tag.name == "OLEObject" { output.notices.insert(.notRead) }
            // A locked canvas has its words in place. Word shows none of the
            // drawing text elsewhere, or keeps it in a part of its own.
            let isCanvas = ["t", "p", "br"].contains(tag.name) && frames.contains { $0.space == .drawing && $0.name == "lockedCanvas" }
            if tag.name == "t" {
                guard isCanvas else { return try skip(.unsure, isText: true) }
                return try add(try words())
            }
            if isCanvas, tag.name == "p" {
                frame.isDrawnParagraph = true
                paragraphs.append(Paragraph(style: .init(), isInCell: !cells.isEmpty))
            } else if isCanvas, tag.name == "br" { try add("\n") }
            try hideShape(tag, &frame)
        case .compatibility:
            guard let passed = try takesBranch(tag) else { break }
            return try skip(passed)
        case .embedded:
            output.notices.insert(.notRead)
            return try skip(.hidden)
        case .none, .relationships, .package, .extra, .other:
            return try skip(.unsure)
        }
        frames.append(frame)
    }

    private typealias Tag = XMLScanner.Tag

    private mutating func open(_ tag: Tag, _ parent: Frame, _ frame: inout Frame) throws {
        switch tag.name {
        case "r":
            frame.isInRun = true
            runs.append(Run())
        case "p":
            paragraphs.append(Paragraph(style: output.styles.paragraph(nil), isInCell: !cells.isEmpty))
        case "tbl":
            tables.append(Table(styleVisibility: output.styles.visibility(of: nil, .table)))
        case "tr":
            guard !tables.isEmpty else { throw DocumentError.unreadable }
            tables[tables.count - 1].cells = []
            tables[tables.count - 1].isHeader = false
            tables[tables.count - 1].rowVisibility = .shown
            tables[tables.count - 1].isRowDeleted = false
        case "tc":
            guard !tables.isEmpty else { throw DocumentError.unreadable }
            tables[tables.count - 1].cellVisibility = .shown
            tables[tables.count - 1].isCellDeleted = false
            cells.append([])
        case "del", "moveFrom":
            // In properties these mark the paragraph's end or the whole row.
            if parent.matches("rPr") {
                let owner = frames.dropLast().last
                if owner?.matches("pPr") == true, !paragraphs.isEmpty {
                    paragraphs[paragraphs.count - 1].isMarkDeleted = true
                } else if owner?.isInRun == true, !runs.isEmpty {
                    runs[runs.count - 1].hidesItself = true
                }
            } else if parent.matches("trPr"), !tables.isEmpty {
                tables[tables.count - 1].isRowDeleted = true
            } else if parent.space == .math, parent.isInRun, !runs.isEmpty {
                // Deleted math holds the mark, not the other way round.
                runs[runs.count - 1].hidesItself = true
                frame.isInRun = true
            }
            hide(&frame, .hidden)
            frame.isDeleted = true
        case "ins", "moveTo":
            frame.isInRun = parent.space == .math && parent.isInRun
        case "fldSimple":
            let code = try scanner.value(.word, "instr", of: tag, limit: .max) ?? ""
            if Self.hasNoResult(code) { hide(&frame, .hidden) }
        case "txbxContent":
            frame.fieldFloor = fields.count
        case "footnote", "endnote":
            frame.fieldFloor = fields.count
            note = nil
            guard case .notes(let kind) = story, kind.rawValue == tag.name,
                  let id = try scanner.value(.word, "id", of: tag), let number = output.notes[kind]?[id]
            else {
                // A note nothing shown refers to, such as a deleted one.
                hide(&frame, .hidden)
                return
            }
            guard notesSeen.insert(id).inserted else { return hide(&frame, .unsure) }
            guard try ["normal", nil].contains(scanner.value(.word, "type", of: tag)) else { return hide(&frame, .hidden) }
            note = number
        case "sectPr":
            section = Section()
        default: break
        }
    }

    /// Elements read at once, content and all.
    private mutating func leaf(_ tag: Tag, _ parent: Frame) throws {
        var skipped = WordVisibility.unsure
        func value() throws -> String? { try scanner.value(.word, "val", of: tag) }

        if parent.isInRun {
            switch tag.name {
            case "t": return try add(try words())
            case "delText", "delInstrText": skipped = .hidden
            case "instrText":
                let code = try words()
                if let last = fields.indices.last, !fields[last].isInResult, fields[last].code.utf8.count < 64,
                   !parent.isDeleted || fields[last].isDeleted {
                    fields[last].code += String(code.prefix(64))
                }
                return
            case "tab", "ptab": try add("\t")
            case "br", "cr": try add("\n")
            case "noBreakHyphen": try add("-")
            case "sym":
                try add(WordSymbol.text(
                    font: scanner.value(.word, "font", of: tag), code: scanner.value(.word, "char", of: tag)))
            case "footnoteReference", "endnoteReference":
                let kind: WordNoteKind = tag.name == "footnoteReference" ? .footnote : .endnote
                if story == .body, isShown, !paragraphs.isEmpty, let id = try scanner.value(.word, "id", of: tag) {
                    try add(" [\(kind.rawValue) \(output.number(of: kind, id: id))]")
                }
            case "fldChar": try field(try scanner.value(.word, "fldCharType", of: tag), isDeleted: parent.isDeleted)
            default: break
            }
        } else if parent.space == .word {
            // Properties. Those of an old version never get here.
            let owner = frames.dropLast().last
            switch (parent.name, tag.name) {
            // `webHidden` is hidden in Word's web view only.
            case ("rPr", "vanish"), ("rPr", "specVanish"):
                if owner?.isInRun == true, !runs.isEmpty {
                    let hides = try scanner.isOn(tag)
                    runs[runs.count - 1].hidesItself = hides || runs[runs.count - 1].hidesItself == true
                    // Twice isn't valid, and could mean either.
                    if !runs[runs.count - 1].toggles.insert(tag.name).inserted { runs[runs.count - 1].isDoubtful = true }
                }
            case ("rPr", "rStyle"):
                if owner?.isInRun == true, !runs.isEmpty { runs[runs.count - 1].style = try value() }
            case ("pPr", "pStyle"):
                if let last = paragraphs.indices.last {
                    paragraphs[last].style = try output.styles.paragraph(value())
                    paragraphs[last].isHeading = paragraphs[last].style.isHeading
                }
            case ("pPr", "outlineLvl"):
                if let last = paragraphs.indices.last, let level = try value().flatMap({ Int($0) }) {
                    paragraphs[last].isHeading = (0...8).contains(level)
                }
            case ("numPr", "numId"):
                if let last = paragraphs.indices.last { paragraphs[last].list = try value() }
            case ("numPr", "ilvl"):
                if let last = paragraphs.indices.last { paragraphs[last].level = try value().flatMap { Int($0) } }
            case ("tblPr", "tblStyle"):
                if let last = tables.indices.last { tables[last].styleVisibility = try output.styles.visibility(of: value(), .table) }
            case ("trPr", "tblHeader"):
                if let last = tables.indices.last { tables[last].isHeader = try scanner.isOn(tag) }
            case ("trPr", "hidden"):
                if let last = tables.indices.last, try scanner.isOn(tag) { tables[last].rowVisibility = .unsure }
            case ("tcPr", "cellDel"):
                if let last = tables.indices.last { tables[last].isCellDeleted = true }
            case ("tcPr", "vMerge"), ("tcPr", "hMerge"):
                // Covered by the cell it is merged into. Word keeps its text
                // in the file and shows none of it.
                if let last = tables.indices.last, try value() != "restart" { tables[last].cellVisibility = .unsure }
            case ("tcPr", "cellMerge"):
                if let last = tables.indices.last, try scanner.value(.word, "vMerge", of: tag) != "rest" {
                    tables[last].cellVisibility = .unsure
                }
            case ("sectPr", "headerReference"), ("sectPr", "footerReference"):
                if let id = try scanner.value(.relationships, "id", of: tag) {
                    let page = try scanner.value(.word, "type", of: tag) ?? "default"
                    section.margins["\(tag.name.prefix(6)) \(page)"] = id
                }
            case ("sectPr", "titlePg"): section.hasFirstPage = try scanner.isOn(tag)
            case (_, "altChunk"), (_, "subDoc"):
                if isShown { output.notices.insert(.notRead) }
            case (_, let name) where name.hasSuffix("Change"):
                // How it was before a tracked change.
                skipped = .hidden
            default: break
            }
        }
        try skip(skipped, isText: tag.name == "t")
    }

    private mutating func end() throws {
        guard let frame = frames.popLast() else { throw DocumentError.unreadable }
        if frame.isInRun, frame.name == "r" { runs.removeLast() }
        if let floor = frame.fieldFloor {
            // A field can't reach out of a text box or a note.
            if fields.dropFirst(floor).contains(where: \.isHiding) { output.notices.insert(.unsure) }
            while fields.count > floor { endField() }
        }
        if frame.isDrawnParagraph { try endParagraph() }
        guard frame.space == .word else { return }
        switch frame.name {
        case "p": try endParagraph()
        case "tc": try endCell()
        case "tr": try endRow()
        case "tbl": tables.removeLast()
        case "sectPr": endSection(frame)
        default: break
        }
    }

    /// Passes over the open element and all in it. If that might be text
    /// Word shows, the file will say something was left out.
    private mutating func skip(_ visibility: WordVisibility, isText: Bool = false, refusing names: Set<String> = []) throws {
        var depth = 1
        var isText = isText
        while depth > 0, let event = try scanner.next() {
            switch event {
            case .start(let tag):
                depth += 1
                isText = tag.name == "t"
                if tag.space == .word, names.contains(tag.name) { throw DocumentError.unreadable }
            case .end:
                depth -= 1
                isText = false
            case .text(let text):
                if visibility == .unsure, isText, isShown, !output.notices.contains(.unsure),
                   try !scanner.text(text).allSatisfy(\.isWhitespace) {
                    output.notices.insert(.unsure)
                }
            }
        }
    }

    /// The text of the open element, which ends here.
    private mutating func words() throws -> String {
        var result = ""
        var depth = 1
        while depth > 0, let event = try scanner.next() {
            switch event {
            case .start: depth += 1
            case .end: depth -= 1
            case .text(let text) where depth == 1:
                // A line break inside `w:t` is only how the XML was written.
                result += try String(decoding: scanner.text(text).utf8.map { $0 < 0x20 ? 0x20 : $0 }, as: UTF8.self)
            case .text: break
            }
        }
        return result
    }

    // MARK: - What is shown

    private var isShown: Bool { hidingFields == 0 && frames.last?.visibility == .shown }

    private func hide(_ frame: inout Frame, _ visibility: WordVisibility) {
        if frame.visibility != .hidden, visibility != .shown { frame.visibility = visibility }
    }

    private mutating func hideLast(_ visibility: WordVisibility) { hide(&frames[frames.count - 1], visibility) }

    /// Called before every child. An element's properties come first, and
    /// what they hide is settled before its content begins. Properties after
    /// content are refused: the text before them has been passed on.
    private mutating func settle(before tag: Tag) throws {
        let last = frames.count - 1
        let frame = frames[last]
        guard !frame.isSettled || (tag.space == .word && Self.properties.values.contains(tag.name)) else { return }
        let isRun = frame.isInRun && frame.name == "r"
        guard isRun || (frame.space == .word && Self.properties[frame.name] != nil) else { return }
        if tag.space == .word, tag.name == Self.properties[frame.name] {
            guard !frame.isSettled else { throw DocumentError.unreadable }
            return
        }
        guard !frame.isSettled, !(tag.space == .word && Self.quiet.contains(tag.name)),
              !(tag.space == .math && tag.name == "rPr"),
              !(frame.space == .math && tag.space == .word && ["ins", "del", "moveTo", "moveFrom"].contains(tag.name))
        else { return }
        frames[last].isSettled = true

        if isRun, let run = runs.last {
            if let hides = run.hidesItself {
                if hides { hideLast(run.isDoubtful ? .unsure : .hidden) }
            } else {
                hideLast(output.styles.visibility(
                    run: run.style, inside: [paragraphs.last?.style.visibility ?? .shown] + tables.map(\.styleVisibility)))
            }
        } else if frame.name == "tr", let table = tables.last {
            hideLast(table.isRowDeleted ? .hidden : table.rowVisibility)
            if table.isRowDeleted { frames[last].isDeleted = true }
        } else if frame.name == "tc", let table = tables.last {
            hideLast(table.isCellDeleted ? .hidden : table.cellVisibility)
            if table.isCellDeleted { frames[last].isDeleted = true }
        }
    }

    /// A shape can be hidden as a whole, with the text box in it.
    private mutating func hideShape(_ tag: Tag, _ frame: inout Frame) throws {
        if tag.name == "docPr" || tag.name == "cNvPr" {
            if let hidden = try scanner.value(.none, "hidden", of: tag), !["0", "false", "off"].contains(hidden) {
                hideLast(.hidden)
                // In a canvas the name sits one level further in.
                if frames.count > 1, frames[frames.count - 1].name.hasPrefix("nv") { hide(&frames[frames.count - 2], .hidden) }
            }
        } else if let style = try scanner.value(.none, "style", of: tag, limit: .max) {
            let plain = style.lowercased().filter { !$0.isWhitespace }
            if plain.contains("visibility:hidden") || plain.contains("display:none") { hide(&frame, .hidden) }
        }
    }

    private mutating func showPhantom() {
        guard let at = frames.lastIndex(where: { $0.space == .math && $0.name == "phant" }), at > 0 else { return }
        // Its properties are open too, but they hold no text.
        frames[at].visibility = frames[at - 1].visibility
    }

    /// One branch of `mc:AlternateContent`, since they say the same thing
    /// twice. Nil when it is taken, or how to pass over it: a choice that
    /// isn't understood may be what Word shows, so any text in it is a doubt.
    private mutating func takesBranch(_ tag: Tag) throws -> WordVisibility? {
        let last = frames.count - 1
        if tag.name == "AlternateContent" { return nil }
        guard ["Choice", "Fallback"].contains(tag.name), frames[last].space == .compatibility,
              frames[last].name == "AlternateContent" else { return .unsure }
        guard !frames[last].hasBranch else { return .hidden }
        if tag.name == "Choice" {
            let needs = try (scanner.value(.none, "Requires", of: tag) ?? "").split(separator: " ")
                .map { scanner.space(ofPrefix: String($0)) }
            if needs.contains(.embedded) { output.notices.insert(.notRead) }
            let readable: [XMLSpace?] = [.word, .math, .relationships, .drawing, .extra]
            guard !needs.isEmpty, needs.allSatisfy(readable.contains) else { return .unsure }
        }
        frames[last].hasBranch = true
        return nil
    }

    // MARK: - Fields

    /// Fields that show nothing, whatever result the file gives them.
    private static func hasNoResult(_ code: String) -> Bool {
        let name = code.prefix(64).split(whereSeparator: \.isWhitespace).first?.uppercased() ?? ""
        return ["SET", "ASK", "PRIVATE", "XE", "TC", "TA", "RD"].contains(name)
    }

    private mutating func field(_ mark: String?, isDeleted: Bool) throws {
        if mark == "begin" {
            fields.append(Field(isDeleted: isDeleted))
            hidingFields += 1
            return
        }
        let floor = frames.last { $0.fieldFloor != nil }?.fieldFloor ?? 0
        // A deleted mark can't change a field that isn't deleted.
        guard fields.count > floor, let last = fields.last, !isDeleted || last.isDeleted else { return }
        if mark == "end" {
            endField()
        } else if mark == "separate", !last.isInResult {
            fields[fields.count - 1].isInResult = true
            fields[fields.count - 1].hasNoResult = Self.hasNoResult(last.code)
            if !fields[fields.count - 1].isHiding { hidingFields -= 1 }
        }
    }

    private mutating func endField() {
        if fields.removeLast().isHiding { hidingFields -= 1 }
    }

    // MARK: - Text

    private mutating func add(_ text: String) throws {
        guard !text.isEmpty else { return }
        guard isShown, let last = paragraphs.indices.last else {
            if let last = paragraphs.indices.last { paragraphs[last].hasLeftOut = true }
            // Not in a paragraph, or in something we can't judge.
            if hidingFields == 0, frames.last?.visibility != .hidden, !text.allSatisfy(\.isWhitespace) {
                output.notices.insert(.unsure)
            }
            return
        }
        try output.charge(text)
        paragraphs[last].text += text
    }

    private mutating func endParagraph() throws {
        let paragraph = paragraphs.removeLast()
        let words = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty item has a number too, and the next one counts on from it.
        guard !words.isEmpty || !(paragraph.hasLeftOut || paragraph.isMarkDeleted) else { return }
        let mark = output.lists.next(
            paragraph.list ?? paragraph.style.list,
            level: paragraph.level ?? (paragraph.list == nil ? paragraph.style.level : 0), in: output.numbering)
        guard !words.isEmpty else { return }
        try output.charge(mark)
        let text = mark + words
        if paragraph.isInCell, !cells.isEmpty {
            cells[cells.count - 1].append(text)
        } else {
            place(text, isHeading: paragraph.isHeading)
        }
    }

    private func place(_ text: String, isHeading: Bool) {
        switch story {
        case .body: if isHeading { output.addHeading(text) } else { output.addParagraph(text) }
        case .notes: if let note { output.addToNote(note, text) }
        case .margin(_, let place): output.add(text, place: place)
        }
    }

    private mutating func endCell() throws {
        let cell = cells.removeLast()
        guard let last = tables.indices.last else { return }
        try output.charge(" | ")
        if !tables[last].isCellDeleted { tables[last].cells.append(cell.joined(separator: " ")) }
    }

    private mutating func endRow() throws {
        guard let last = tables.indices.last else { return }
        let cells = tables[last].cells
        tables[last].cells = []
        guard cells.contains(where: { !$0.isEmpty }) else { return }
        let text = cells.joined(separator: " | ")
        guard story == .body else { return place(text, isHeading: false) }
        let number = tables[last].number ?? output.newTable()
        tables[last].number = number
        tables[last].row += 1
        output.addRow(text, table: number, row: tables[last].row, isHeader: tables[last].isHeader)
    }

    // MARK: - Headers and footers

    /// Notes which headers and footers this section shows. A first-page one
    /// stays in the file, unseen, when the section has no first page.
    private mutating func endSection(_ frame: Frame) {
        guard story == .body, isShown, frames.last?.matches("body") == true || frames.last?.matches("pPr") == true,
              // The break itself was deleted, and its settings with it.
              frames.last?.matches("pPr") != true || paragraphs.last?.isMarkDeleted != true else { return }
        margins.merge(section.margins) { _, new in new }
        for kind in WordMarginKind.allCases {
            for (page, isUsed) in [("first", section.hasFirstPage), ("default", true), ("even", output.hasEvenPages)] {
                if isUsed, let id = margins["\(kind.rawValue) \(page)"] { output.show(kind, id: id) }
            }
        }
    }
}

/// `w:sym` names a character of a font. Symbol fonts have their own codes,
/// which as plain characters would be blank boxes.
enum WordSymbol {
    static func text(font: String?, code: String?) -> String {
        guard let code = code.flatMap({ UInt32($0, radix: 16) }) else { return "" }
        let font = font?.lowercased() ?? ""
        let low = (0xF000...0xF0FF).contains(code) ? code - 0xF000 : code
        if font == "symbol" {
            if let found = symbol[low] { return found }
            if (0x41...0x5A).contains(low) { return String(Array("ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ")[Int(low) - 0x41]) }
            if (0x61...0x7A).contains(low) { return String(Array("αβχδεφγηιϕκλμνοπθρστυϖωξψζ")[Int(low) - 0x61]) }
            if (0x20...0x3F).contains(low), let scalar = Unicode.Scalar(low) { return String(Character(scalar)) }
        } else if font.hasPrefix("wingdings") {
            if font == "wingdings", let found = wingdings[low] { return found }
            if font == "wingdings 2", let found = wingdings2[low] { return found }
        } else if !(0xE000...0xF8FF).contains(code), code >= 0x20, let scalar = Unicode.Scalar(code) {
            return String(Character(scalar))
        }
        return "[symbol]"
    }

    private static let symbol: [UInt32: String] = [
        0xA3: "≤", 0xA5: "∞", 0xAB: "↔", 0xAC: "←", 0xAD: "↑", 0xAE: "→", 0xAF: "↓", 0xB0: "°", 0xB1: "±",
        0xB3: "≥", 0xB4: "×", 0xB7: "•", 0xB8: "÷", 0xB9: "≠", 0xBA: "≡", 0xBB: "≈", 0xBC: "…", 0xDE: "⇒",
    ]
    private static let wingdings: [UInt32: String] = [
        0x6C: "●", 0x6E: "■", 0x6F: "□", 0x71: "❑", 0x76: "❖", 0x9F: "•", 0xA7: "▪", 0xA8: "◻", 0xD8: "➢",
        0xDF: "←", 0xE0: "→", 0xE1: "↑", 0xE2: "↓", 0xFB: "✗", 0xFC: "✓", 0xFD: "☒", 0xFE: "☑",
    ]
    private static let wingdings2: [UInt32: String] = [
        0x50: "✓", 0x4F: "✗", 0x51: "☒", 0x52: "☑", 0xA3: "☐",
    ]
}
