import ContextDomain
import CoreGraphics
import Foundation
import PDFKit

/// The words of one page, matched against how the page looks.
///
/// Two rules decide what comes out. What the page shows is a passage with a
/// place, so the person can leave it out. What nobody can see on the page is
/// not handed on as if it were there.
struct PDFPageText {
    /// Below this many letters and digits a page counts as a picture of text.
    static let almostNoText = 20
    /// Images covering more of the page than this may hold words too. A logo
    /// is smaller.
    static let imageShare = 0.05
    /// Difference between the lightest and darkest pixel, of 255, that an eye
    /// can still see.
    static let visibleContrast = 24

    struct Word {
        var text: String
        /// Nil when it isn't on the page.
        var area: PassageArea?
        /// In the page's own space.
        var rect: CGRect
        var isHidden = false
        /// The pixels can't settle whether it can be seen.
        var needsVision = false
        /// Hebrew, Arabic and the scripts between them.
        var isRightToLeft: Bool { text.unicodeScalars.contains { (0x590...0x8FF).contains($0.value) } }
    }

    private let page: PDFPage
    private let number: Int
    private let sheet: CGContext
    private var words: [Word] = []
    /// Words PDFKit gives no place for.
    private var hasLostWords = false
    /// Form fields, stamps, free text and drawings on top of the page.
    private var notes: [Word] = []
    private let imageShareHere: Double
    /// Drawn, and neither a known word nor a picture.
    private var shapes: DrawnShapes?

    init(_ page: PDFPage, number: Int) throws {
        self.page = page
        self.number = number
        sheet = try PDFReader.draw(page, longSide: PDFReader.longSide)

        let crop = page.bounds(for: .cropBox)
        let images = page.pageRef.map(PDFImagePlaces.init)
        let places = images?.places.map { $0.intersection(crop) }.filter { !$0.isEmpty } ?? []
        imageShareHere = images?.isUnsure == true
            ? 1 : places.reduce(0) { $0 + $1.width * $1.height } / (crop.width * crop.height)
        let mayHideInImages = images?.isUnsure == true || imageShareHere >= Self.imageShare

        readWords()
        for at in words.indices {
            guard let area = words[at].area, !isTiny(words[at].rect, crop) else { words[at].isHidden = true; continue }
            let center = CGPoint(x: words[at].rect.midX, y: words[at].rect.midY)
            if mayHideInImages, images?.isUnsure == true || places.contains(where: { $0.contains(center) }) {
                words[at].needsVision = true
            } else {
                words[at].isHidden = !isVisible(area, isWord: words[at].text.contains { $0.isLetter || $0.isNumber })
            }
        }
        findOverlaps()
        readNotes()
        // Where the pictures alone send the page to Vision, this can't add
        // anything.
        if imageShareHere < Self.imageShare {
            shapes = DrawnShapes(on: sheet, outside: (words + notes).filter { !$0.isHidden }.compactMap(\.area)
                + places.compactMap { PDFReader.displayArea($0, on: page, number: number) })
        }
    }

    // MARK: - Passages

    /// Is there something that only Vision can read?
    private var needsVision: Bool {
        guard let shapes else { return true }
        let letters = words.reduce(0) { $0 + ($1.isHidden ? 0 : Self.letters($1.text).count) }
        return shapes.mayBeWords || letters < Self.almostNoText && !shapes.isEmpty || words.contains(where: \.needsVision)
    }

    func passages(includesHidden: Bool, recognizer: (any TextRecognizing)?) throws -> [Passage] {
        var words = words
        var blocks: [RecognizedBlock] = []
        let needsVision = needsVision
        var isBlind = recognizer == nil
        if needsVision, let recognizer {
            guard let image = sheet.makeImage() else { throw VisualDocumentError.damaged }
            do { blocks = try recognizer.recognizeText(in: image) } catch VisualDocumentError.visionFailed { isBlind = true }
            for at in words.indices where !isBlind && words[at].needsVision { words[at].isHidden = !Self.isRead(words[at], in: blocks) }
        }
        // Without Vision nobody knows whether these can be seen.
        words.removeAll { isBlind && $0.needsVision }
        let seen = words.filter { !$0.isHidden }
        let known = seen + notes.filter { !$0.isHidden }
        blocks.removeAll { Self.isKnown($0, from: known) }

        let place = "Page \(number)"
        func passage(_ part: Character, _ index: Int, _ text: String, _ areas: [PassageArea], _ place: String = place) -> Passage {
            Passage(id: Passage.id(part, number, index + 1), text: text, place: place, areas: areas)
        }
        var found = paragraphs(seen).enumerated().map { passage("p", $0, $1.text, $1.areas) }
        let extra = notes.filter { !$0.isHidden }.enumerated().map { passage("a", $0, $1.text, $1.area.map { [$0] } ?? []) }
            + blocks.enumerated().map { passage("r", $0, $1.text, [$1.area(onPage: number)]) }
        for one in extra { found.insert(one, at: Self.spot(for: one, in: found)) }

        // Say what is missing. Nothing is dropped without a word.
        let hidden = paragraphs((words + notes).filter(\.isHidden))
        if includesHidden {
            found += hidden.enumerated().map { passage("h", $0, $1.text, $1.areas, "\(place), hidden") }
        } else if !hidden.isEmpty {
            found.append(passage("h", 0, "\(place) has text that can't be seen on the page. Context left it out.",
                                 hidden.flatMap(\.areas), "\(place), hidden"))
        }
        if hasLostWords {
            // They may show anywhere, so marking this covers the whole page.
            found.append(passage("u", 0, "\(place) has words that Context couldn't place on the page. It left them out.",
                                 [PassageArea(page: number, x: 0, y: 0, width: 1, height: 1)]))
        }
        if needsVision, isBlind {
            found.append(passage("u", 1, "\(place) has pictures or drawings, and Context couldn't check them for words. If there are any, they are missing here.",
                                 [PassageArea(page: number, x: 0, y: 0, width: 1, height: 1)]))
        }
        return found
    }

    /// Before the first passage that starts lower in the same column.
    private static func spot(for one: Passage, in found: [Passage]) -> Int {
        guard let mine = one.areas.first else { return found.count }
        return found.firstIndex {
            guard let other = $0.areas.first else { return false }
            return other.y > mine.y && other.x < mine.x + mine.width && mine.x < other.x + other.width
        } ?? found.count
    }

    /// Words into lines and lines into paragraphs, by where they are. PDFKit
    /// puts line breaks where it likes: a whole column can be one line.
    private func paragraphs(_ words: [Word]) -> [(text: String, areas: [PassageArea])] {
        struct Paragraph {
            var words: [Word]
            /// Everything on the last row, and its latest piece.
            var row: CGRect
            var lines: [CGRect]
        }
        var all: [Paragraph] = []
        let width = page.bounds(for: .cropBox).width
        for word in words {
            let rect = word.rect
            func isSameRow(_ other: CGRect) -> Bool {
                min(rect.maxY, other.maxY) - max(rect.minY, other.minY) > 0.5 * min(rect.height, other.height)
            }
            /// From the word before to this one, in the direction it is read.
            func distance(from last: CGRect) -> CGFloat {
                word.isRightToLeft && rect.minX < last.minX ? last.minX - rect.maxX : rect.minX - last.maxX
            }
            // The latest few only: text jumps between columns, not further.
            let at = all.indices.suffix(4).last { index in
                let last = all[index].lines[all[index].lines.count - 1], row = all[index].row
                if isSameRow(last) {
                    let gap = distance(from: last), size = max(rect.height, last.height)
                    if gap > -size, gap <= 2 * size { return true }
                    // Further apart it is a cell of a table, or the next
                    // column if there is a long line before it.
                    return gap > 0 && index == all.count - 1 && last.width < 0.2 * width
                }
                let gap = row.minY - rect.maxY
                return gap <= 0.6 * min(rect.height, row.height) && gap > -0.5 * rect.height
                    && rect.minX < row.maxX && row.minX < rect.maxX
            }
            guard let at else {
                all.append(Paragraph(words: [word], row: rect, lines: [rect]))
                continue
            }
            all[at].words.append(word)
            let end = all[at].lines.count - 1
            if isSameRow(all[at].lines[end]) {
                all[at].row = all[at].row.union(rect)
                if distance(from: all[at].lines[end]) <= 2 * rect.height { all[at].lines[end] = all[at].lines[end].union(rect) } else { all[at].lines.append(rect) }
            } else {
                all[at].row = rect
                all[at].lines.append(rect)
            }
        }
        return all.map { paragraph in
            (paragraph.words.map(\.text).joined(separator: " "),
             paragraph.lines.compactMap { line in
                 // Room for the parts of letters that stick out.
                 let crop = page.bounds(for: .cropBox)
                 return PDFReader.displayArea(
                     line.insetBy(dx: -max(1.5, crop.width * 0.004), dy: -max(1.5, line.height * 0.12)), on: page, number: number)
             })
        }
    }

    // MARK: - What is on the page

    private mutating func readWords() {
        let text = page.string ?? ""
        for piece in text.split(whereSeparator: \.isWhitespace) {
            let range = NSRange(piece.startIndex..<piece.endIndex, in: text)
            guard let rect = page.selection(for: range)?.bounds(for: page), !rect.isEmpty, !rect.isInfinite else {
                hasLostWords = true
                continue
            }
            // Some fonts have "ffi" as one character. Nobody types that.
            let isJoined = piece.unicodeScalars.contains { (0xFB00...0xFB06).contains($0.value) }
            let word = isJoined ? String(piece).precomposedStringWithCompatibilityMapping : String(piece)
            words.append(Word(text: word, area: PDFReader.displayArea(rect, on: page, number: number), rect: rect))
        }
    }

    /// What else the page draws. Left alone are links and pop-ups, which draw
    /// nothing, and marks on words that are passages already.
    private mutating func readNotes() {
        for note in page.annotations where note.shouldDisplay && !["Link", "Popup"].contains(note.type) {
            guard let area = PDFReader.displayArea(note.bounds, on: page, number: number) else { continue }
            let isMarker = ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(note.type)
            if isMarker, words.contains(where: { word in word.area.map { Self.share(of: $0, in: area) > 0.5 } ?? false }) { continue }
            let text = Self.words(of: note)
            var word = Word(text: text ?? Self.name(of: note), area: area, rect: note.bounds)
            word.isHidden = !isVisible(area, isWord: false)
            // An empty box says nothing, seen or not.
            if text == nil, word.isHidden || note.type == "Widget" { continue }
            notes.append(word)
        }
    }

    private static func words(of note: PDFAnnotation) -> String? {
        let text: String? = switch (note.type, note.widgetFieldType) {
        case ("Widget", .button): note.buttonWidgetState == .onState ? "Checked" : note.caption
        case ("Widget", .signature): "Signature"
        case ("Widget", _): note.widgetStringValue
        case ("FreeText", _): note.contents
        // The name is what PDFKit writes on a stamp that has no look of its
        // own. With one, the name may be missing or something else.
        case ("Stamp", _):
            note.contents ?? (note.hasAppearanceStream ? nil : note.stampName?.trimmingCharacters(in: ["/"]))
        // What a sticky note says isn't on the page, only its icon is.
        default: nil
        }
        return text?.contains { !$0.isWhitespace } == true ? text : nil
    }

    private static func name(of note: PDFAnnotation) -> String {
        switch note.type {
        case "Stamp": "Stamp"
        case "Text": "Note"
        case "FileAttachment": "Attached file"
        default: "Drawing"
        }
    }

    // MARK: - What can be seen

    private func isTiny(_ rect: CGRect, _ crop: CGRect) -> Bool {
        // Under one point, or the same part of a page measured in other units.
        min(rect.width, rect.height) < min(1, 0.0012 * max(crop.width, crop.height))
    }

    /// Does anything in this place differ from the rest of it?
    private func isVisible(_ area: PassageArea, isWord: Bool) -> Bool {
        guard let data = sheet.data else { return false }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        // Letters fill the middle. The edges may hold the line above. A dash
        // or a dot can be anywhere.
        let edge = isWord ? 0.15 : 0
        let across = Self.span(area.x, area.width, 0, sheet.width)
        let down = Self.span(area.y, area.height, edge, sheet.height)
        var low = [255, 255, 255], high = [0, 0, 0]
        for y in down {
            for x in across {
                for color in 0..<3 {
                    let value = Int(pixels[y * sheet.bytesPerRow + x * 4 + color])
                    low[color] = min(low[color], value)
                    high[color] = max(high[color], value)
                }
            }
            if (0..<3).contains(where: { high[$0] - low[$0] >= Self.visibleContrast }) { return true }
        }
        return false
    }

    /// Two different words in one place: one may be under the other.
    private mutating func findOverlaps() {
        let width = 500, height = 500
        var owner = [Int32](repeating: -1, count: width * height)
        for at in words.indices where !words[at].isHidden {
            guard let area = words[at].area else { continue }
            var others: [Int: Int] = [:]
            let across = Self.span(area.x, area.width, 0.1, width), down = Self.span(area.y, area.height, 0.25, height)
            for y in down {
                for x in across {
                    let other = Int(owner[y * width + x])
                    if other >= 0 { others[other, default: 0] += 1 }
                    owner[y * width + x] = Int32(at)
                }
            }
            for (other, count) in others where 2 * count > across.count * down.count && words[other].text != words[at].text {
                words[other].needsVision = true
                words[at].needsVision = true
            }
        }
    }

    /// The pixels of a stretch given in fractions, less `edge` at both ends.
    /// Never empty.
    private static func span(_ start: Double, _ length: Double, _ edge: Double, _ size: Int) -> Range<Int> {
        let first = min(size - 1, max(0, Int((start + length * edge) * Double(size))))
        return first..<min(size, max(first + 1, Int(((start + length * (1 - edge)) * Double(size)).rounded(.up))))
    }

    // MARK: - Vision's words against PDFKit's

    static func letters(_ text: String) -> [Character] { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// How much of `inner` lies in `outer`, from 0 to 1.
    private static func share(of inner: PassageArea, in outer: PassageArea) -> Double {
        let width = min(inner.x + inner.width, outer.x + outer.width) - max(inner.x, outer.x)
        let height = min(inner.y + inner.height, outer.y + outer.height) - max(inner.y, outer.y)
        return width > 0 && height > 0 ? width * height / (inner.width * inner.height) : 0
    }

    /// Vision reads about the same word in this place.
    static func isRead(_ word: Word, in blocks: [RecognizedBlock]) -> Bool {
        guard let area = word.area else { return false }
        let wanted = letters(word.text)
        return blocks.contains { block in
            guard share(of: area, in: block.area(onPage: area.page)) > 0.4 else { return false }
            // Vision doesn't know every script. There, a place is enough.
            let isForeign = word.text.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
            return wanted.isEmpty || isForeign || contains(letters(block.text), about: wanted)
        }
    }

    /// Nearly all of the block's letters are known, in the same place. A row
    /// that is only partly known stays, or its other part would be lost.
    static func isKnown(_ block: RecognizedBlock, from known: [Word]) -> Bool {
        let place = block.area(onPage: 1)
        let count = known.reduce(0) { sum, word in
            guard let area = word.area else { return sum }
            let isHere = max(share(of: area, in: place), share(of: place, in: area)) > 0.4
            return sum + (isHere ? letters(word.text).count : 0)
        }
        return Double(count) >= 0.85 * Double(letters(block.text).count) && count > 0
    }

    /// Is `word` somewhere in `text`, give or take one letter in four?
    static func contains(_ text: [Character], about word: [Character]) -> Bool {
        var costs = Array(0...word.count)
        var best = word.count
        for letter in text {
            var before = costs[0]
            for at in 1..<costs.count {
                let cost = min(costs[at] + 1, costs[at - 1] + 1, before + (word[at - 1] == letter ? 0 : 1))
                (before, costs[at]) = (costs[at], cost)
            }
            best = min(best, costs[word.count])
        }
        return best <= word.count / 4
    }
}
