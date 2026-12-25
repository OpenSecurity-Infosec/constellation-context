@testable import ContextDocuments
@testable import ContextDomain
import Foundation
import Testing

/// A small file can't use up memory or time. These count bytes and steps,
/// never seconds, so a busy Mac can't fail them.
@Suite struct WordBoundsTests {
    private func file(_ data: Data, in folder: WordFolder) throws -> DocumentFile {
        try DocumentFile(reading: folder.add("a.docx", data))
    }

    @Test func allPartsTogetherAreBoundedAsTheyUnpack() throws {
        let folder = try WordFolder()
        let numbers = Array(1...60)
        let filler = "<!--" + String(repeating: " ", count: 200_000) + "-->"
        let parts = numbers.map { ("header\($0).xml", Docx.part("hdr", filler)) }
        let body = "<w:p><w:pPr>" + numbers.map {
            "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"header\($0)\"/></w:sectPr>"
        }.joined() + "</w:pPr></w:p>"
        let data = Docx.file(body, parts)
        // 12 MB in 60 parts, each well within its own limit. The real total
        // is `largestUnpacked`; a smaller one here keeps the test quick.
        let meter = UnpackMeter(limit: 2_000_000)
        #expect(throws: DocumentError.tooLarge(limit: 2_000_000)) {
            try WordReader.read(file(data, in: folder), meter: meter)
        }
        #expect(meter.unpacked <= 2_000_000 + UnpackMeter.pieceSize)
    }

    /// The stated size is 1,000 bytes; the entry holds 9 MB.
    @Test func aFalseSizeStopsAtThePartLimit() throws {
        let folder = try WordFolder()
        var entries = Docx.entries(Data(repeating: 0x20, count: 9_000_000), [])
        entries[3].declaredUncompressed = 1000
        let meter = UnpackMeter(limit: 1_000_000)
        #expect(throws: DocumentError.tooLarge(limit: 1_000_000)) {
            try WordReader.read(file(ZipBuilder.build(entries), in: folder), meter: meter)
        }
        #expect(meter.unpacked <= 1_000_000 + UnpackMeter.pieceSize)
    }

    @Test func aHugeHeadingIsNotCopied() async throws {
        let heading = String(repeating: "h", count: 1_000_000)
        let body = "<w:p><w:pPr><w:outlineLvl w:val=\"0\"/></w:pPr>\(Docx.r(heading))</w:p>"
            + String(repeating: Docx.p(Docx.r("x")), count: 1000)
        let passages = try await openWord(Docx.file(body)).passagesForPerson
        #expect(passages.count == 1001)
        #expect(passages.reduce(0) { $0 + $1.text.utf8.count + $1.place.utf8.count } < 1_050_000)
    }

    @Test func aNoteComesOnce() async throws {
        let marks = "e" + String(repeating: "\u{301}", count: 50_000)
        let text = try await wordText(
            Docx.p(String(repeating: "<w:r><w:footnoteReference w:id=\"1\"/></w:r>", count: 500)),
            [("footnotes.xml", Docx.part("footnotes", "<w:footnote w:id=\"1\">\(Docx.p(Docx.r(marks)))</w:footnote>"))])
        #expect(text.utf8.count < 100_001 + 502 * 14)
        #expect(text.components(separatedBy: "[footnote 1]").count == 502)
    }

    /// One Character, however many marks it carries.
    @Test func textIsCountedInBytes() throws {
        let output = WordOutput(styles: WordStyles(), numbering: [:], hasEvenPages: false)
        let half = "e" + String(repeating: "\u{301}", count: WordReader.largestText / 4)
        #expect(half.count == 1)
        try output.charge(half)
        #expect(throws: DocumentError.tooLarge(limit: WordReader.largestText)) { try output.charge(half) }
    }

    @Test func listNumberingDoesLittleWork() {
        var lists = WordListCounter()
        let formats = Dictionary(uniqueKeysWithValues: (1...40_000).map { ("\($0)", [0: "decimal"]) })
        for id in 1...40_000 { #expect(lists.prefix(list: "\(id)", level: 0, formats: formats) == "1. ") }
        #expect(lists.steps <= 40_000 * 9)
    }

    @Test func listNumbersCountByLevel() {
        var lists = WordListCounter()
        let formats = ["1": [0: "decimal", 1: "lowerLetter", 2: "upperRoman", 3: "none"]]
        let found = [0, 1, 1, 2, 0, 1, 3, 8, -4].map { lists.prefix(list: "1", level: $0, formats: formats) }
        #expect(found == ["1. ", "a. ", "b. ", "I. ", "2. ", "a. ", "", "- ", "3. "])
    }

    /// The task is cancelled from inside, at an exact byte.
    @Test func cancellingStopsUnpackingAtTheNextPiece() async throws {
        let folder = try WordFolder()
        let file = try file(Docx.file(Docx.p(Docx.r(String(repeating: "a", count: 9_000_000)))), in: folder)
        let unpacked = await Task { () -> Int in
            let meter = UnpackMeter(limit: WordReader.largestUnpacked) { total in
                if total > 1_000_000 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            #expect(throws: CancellationError.self) { try WordReader.read(file, meter: meter) }
            return meter.unpacked
        }.value
        #expect(unpacked <= 1_000_000 + 3 * UnpackMeter.pieceSize)
    }

    @Test func cancellingStopsInsideOnePart() async throws {
        let xml = Array(("<a>" + String(repeating: "<b/>", count: 100_000) + "</a>").utf8)
        let events = await Task { () -> Int in
            var events = 0
            #expect(throws: CancellationError.self) {
                var scanner = try XMLScanner(xml)
                while try scanner.next() != nil {
                    events += 1
                    if events == 5000 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            return events
        }.value
        #expect(events <= 5000 + XMLScanner.checkEvery)
    }

    /// Work counts, not events: a tag full of attributes is a lot of it.
    @Test func cancellingStopsBetweenHeavyTags() async throws {
        let tag = "<b" + (0..<190).map { " a\($0)=\"\"" }.joined() + "/>"
        let xml = Array("<a>\(String(repeating: tag, count: 400))</a>".utf8)
        let after = await Task { () -> Int in
            var events = 0
            #expect(throws: CancellationError.self) {
                var scanner = try XMLScanner(xml)
                while try scanner.next() != nil {
                    events += 1
                    if events == 10 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            return events - 10
        }.value
        #expect(after <= 8)
    }

    /// Nothing calls itself, so depth costs no stack. A thread's usual
    /// 512 KB is much less than the main thread has.
    @Test func deepNestingFitsASmallStack() async throws {
        let folder = try WordFolder()
        // 60 tables in tables, 4 elements each, and what is around them.
        let open = "<w:tbl><w:tr><w:tc><w:sdt>", close = "</w:sdt></w:tc></w:tr></w:tbl>"
        let body = String(repeating: open, count: 60) + Docx.p(Docx.r("deep")) + String(repeating: close, count: 60)
        let deep = try file(Docx.file(body), in: folder)
        let texts = await withCheckedContinuation { continuation in
            let thread = Thread {
                let read = try? WordReader.read(deep, meter: UnpackMeter(limit: WordReader.largestUnpacked))
                continuation.resume(returning: read?.map(\.text))
            }
            thread.stackSize = 512 * 1024
            thread.start()
        }
        #expect(texts == ["deep"])
        func nested(_ count: Int) throws -> Int {
            var scanner = try XMLScanner(Array((String(repeating: "<a>", count: count) + String(repeating: "</a>", count: count)).utf8))
            var events = 0
            while try scanner.next() != nil { events += 1 }
            return events
        }
        #expect(try nested(256) == 512)
        #expect(throws: DocumentError.unreadable) { try nested(257) }
    }

    @Test func longTextComesInPiecesThatLoseNothing() throws {
        let words = String(repeating: "a&amp;é\u{1F600}&#x20AC;\n", count: 20_000)
        var scanner = try XMLScanner(Array("<a>\(words)</a>".utf8))
        var text = "", pieces = 0
        while let event = try scanner.next() {
            guard case .text(let piece) = event else { continue }
            text += try scanner.text(piece)
            pieces += 1
        }
        #expect(text == String(repeating: "a&é\u{1F600}€\n", count: 20_000))
        #expect(pieces >= words.utf8.count / (XMLScanner.largestPiece + 16))
    }

    @Test func theReaderHearsTheCallersCancel() async throws {
        let folder = try WordFolder()
        let file = try file(Docx.file(Docx.p(Docx.r("hello"))), in: folder)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await WordReader().passages(of: file)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// What kept Apple's parser busy for 18 seconds is refused at once.
    @Test func tooManyAttributesOrTooLongAnIdAreRefused() async throws {
        let many = (0...XMLScanner.maximumAttributes).map { " a\($0)=\"\"" }.joined()
        await expectWordError(.unreadable, Docx.file("<w:p\(many)/>"))
        await expectWordError(.unreadable, Docx.file("<w:p><w:pPr><w:pStyle w:val=\"\(String(repeating: "s", count: 600))\"/></w:pPr></w:p>"))
    }

    /// 6,000 damaged files, always the same ones. Each gives text or a typed
    /// error, never a trap, and the hidden words never come out.
    @Test func damagedFilesNeverTrapOrLeak() throws {
        var random = SeededRandom(state: 0xC19)
        let styles = Docx.part("styles", "<w:style w:type=\"character\" w:styleId=\"S\"><w:rPr><w:vanish/></w:rPr></w:style>")
        let body = Docx.p(Docx.r("shown") + Docx.r("SECRET", "<w:vanish/>") + "<w:del>\(Docx.r("SECRET"))</w:del>" + Docx.r("SECRET", "<w:rStyle w:val=\"S\"/>")
            + Docx.mark("begin") + Docx.r("SECRET") + Docx.mark("separate") + Docx.r("result") + Docx.mark("end")
            + "<w:r><w:footnoteReference w:id=\"1\"/></w:r>")
            + "<w:tbl><w:tr><w:trPr><w:del/></w:trPr><w:tc>\(Docx.p(Docx.r("SECRET")))</w:tc></w:tr></w:tbl>"
            + "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"header1\"/></w:sectPr>"
        let parts = [("styles.xml", styles), ("header1.xml", Docx.part("hdr", Docx.p(Docx.r("top")))),
                     ("footnotes.xml", Docx.part("footnotes", "<w:footnote w:id=\"1\">\(Docx.p(Docx.r("note")))</w:footnote>"))]
        let whole = Docx.file(body, parts)
        let entries = Docx.entries(Data(Docx.document(body).utf8), parts.map { ($0.0, Data($0.1.utf8)) })
        let folder = try WordFolder()
        var read = 0

        func check(_ data: Data, wordsMayChange: Bool) throws {
            let url = try folder.add("fuzz.docx", data)
            _ = try DocumentRecognizer.recognize(url)
            do {
                let passages = try WordReader.read(DocumentFile(reading: url), meter: UnpackMeter(limit: WordReader.largestUnpacked))
                read += 1
                if !wordsMayChange { #expect(!passages.contains { $0.text.contains("SECRET") }) }
                #expect(passages.allSatisfy { Passage.isValid(id: $0.id) })
            } catch is DocumentError {}
        }
        // The zip itself: bytes changed, pieces cut out or repeated.
        for _ in 0..<3000 {
            var data = whole
            switch random.next(4) {
            case 0: data[random.next(data.count)] = UInt8(random.next(256))
            case 1: for _ in 0..<8 { data[random.next(data.count)] = [0, 0xFF, 0x7F, 0x80][random.next(4)] }
            case 2:
                let from = random.next(data.count)
                data.removeSubrange(from..<min(data.count, from + 1 + random.next(64)))
            default:
                let from = random.next(data.count)
                data.insert(contentsOf: data[from..<min(data.count, from + 1 + random.next(64))], at: random.next(data.count))
            }
            try check(data, wordsMayChange: false)
        }
        // The XML inside a sound zip. A damaged tag can truly unhide text,
        // so this half only proves that nothing traps.
        for _ in 0..<3000 {
            var changed = entries
            let part = 1 + random.next(changed.count - 1)
            var bytes = [UInt8](changed[part].data)
            for _ in 0..<(1 + random.next(3)) {
                let from = random.next(bytes.count)
                switch random.next(3) {
                case 0: bytes[from] = Array("<>/&\"=:! x\0".utf8)[random.next(11)]
                case 1: bytes.removeSubrange(from..<min(bytes.count, from + 1 + random.next(40)))
                default: bytes.insert(contentsOf: bytes[from..<min(bytes.count, from + 1 + random.next(80))], at: random.next(bytes.count))
                }
                if bytes.isEmpty { bytes = [0x20] }
            }
            changed[part].data = Data(bytes)
            try check(ZipBuilder.build(changed), wordsMayChange: true)
        }
        // Some still open, or this would prove little.
        #expect(read > 300)
    }
}

/// SplitMix64: the same numbers every run.
private struct SeededRandom {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(bound))
    }
}
