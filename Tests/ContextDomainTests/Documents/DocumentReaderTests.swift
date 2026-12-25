import CryptoKit
import Darwin
import Foundation
import Testing
@testable import ContextDomain

private struct FakeReader: DocumentReader {
    var formats: Set<DocumentFormat> = [.pdf]
    var passages = [
        Passage(id: "p1#1", text: "Scope", place: "Page 1", areas: [PassageArea(page: 1, x: 0, y: 0, width: 1, height: 0.1)]),
        Passage(id: "p1#2", text: "Fees", place: "Page 1", areas: [PassageArea(page: 1, x: 0, y: 0.5, width: 1, height: 0.1)]),
        Passage(id: "p2#1", text: "Terms", place: "Page 2"),
    ]
    var during: @Sendable (URL) throws -> Void = { _ in }
    func passages(of file: DocumentFile) async throws -> [Passage] {
        try during(file.url)
        return passages
    }
}

@Suite struct DocumentReaderTests {
    let folder: DocumentFolder
    init() throws { folder = try DocumentFolder() }

    // MARK: Opening leaves the file alone

    @Test func openingAnyFormatChangesNothing() async throws {
        let samples: [(DocumentFormat, String, Data)] = [
            (.markdown, "a.md", Data("# Hi\r\n\r\nthere".utf8)), (.plainText, "a.txt", Data("hi".utf8)),
            (.sourceCode, "a.swift", Data("let a = 1".utf8)), (.png, "a.png", Sample.png), (.jpeg, "a.jpg", Sample.jpeg),
            (.gif, "a.gif", Sample.gif), (.webp, "a.webp", Sample.webp), (.heic, "a.heic", Sample.heic),
            (.tiff, "a.tiff", Sample.tiff), (.pdf, "a.pdf", Sample.pdf), (.docx, "a.docx", Sample.word),
            (.sqlite, "a.sqlite", Sample.sqlite), (.csv, "a.csv", Data("a,b\n1,2".utf8)), (.tsv, "a.tsv", Data("a\tb".utf8)),
            (.excalidraw, "a.excalidraw", Data(Sample.drawing.utf8)),
            (.excalidrawMarkdown, "b.excalidraw.md", Data("# Drawing".utf8)), (.unknown, "a.bin", Data([0, 1, 2])),
        ]
        #expect(Set(samples.map(\.0)) == Set(DocumentFormat.allCases))
        #expect(Set(samples.map(\.0.kind)) == Set(DocumentKind.allCases))
        for (format, name, data) in samples {
            let file = try folder.add(name, data)
            var before = stat(), after = stat()
            #expect(lstat(file.path, &before) == 0)
            let opened = try await DocumentRegistry.standard.open(file)
            #expect(lstat(file.path, &after) == 0)
            #expect(opened.file.format == format)
            #expect(try Data(contentsOf: file) == data)
            #expect(before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec)
            #expect(before.st_ino == after.st_ino)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).count == samples.count)
    }

    // MARK: Hashing and errors

    @Test func hashIsStreamedAndCorrect() throws {
        let data = Data((0..<100_003).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let url = try folder.add("big.bin", data)
        var pieces = 0
        let hash = try ReadOnlyFile(url).sha256(pieceSize: 1000) { _ in pieces += 1 }
        #expect(pieces == 101)
        #expect(hash == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        #expect(try DocumentFile(reading: url).hash == hash)
        #expect(try DocumentFile(reading: folder.add("empty", "")).hash.hasPrefix("e3b0c44298fc1c14"))
    }

    @Test func changesDuringHashingAreNoticed() throws {
        let data = Data(repeating: 1, count: 5000)
        let edits: [(URL) throws -> Void] = [
            { try Data(repeating: 2, count: 5000).write(to: $0) },                    // written in place
            { try Data(repeating: 2, count: 5000).write(to: $0, options: .atomic) },  // replaced
            { #expect(truncate($0.path, 1500) == 0) },                                // cut short
            { try FileManager.default.removeItem(at: $0) },
        ]
        for edit in edits {
            let url = try folder.add("a.bin", data)
            #expect(throws: DocumentError.changedWhileReading) {
                try ReadOnlyFile(url).sha256(pieceSize: 1000) { if $0 == 1000 { try edit(url) } }
            }
        }
    }

    @Test func aRewriteWithItsDateSetBackIsNoticed() throws {
        let url = try folder.add("a.bin", Data(repeating: 1, count: 5000))
        let opened = try DocumentFile(reading: url)
        var before = stat(), after = stat()
        #expect(stat(url.path, &before) == 0)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data(repeating: 2, count: 5000))
        let times = [before.st_atimespec, before.st_mtimespec]
        #expect(futimens(handle.fileDescriptor, times) == 0)
        try handle.close()
        #expect(stat(url.path, &after) == 0)
        #expect(before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec)
        #expect(throws: DocumentError.changedWhileReading) { try opened.data(limit: 10_000) }
    }

    @Test func aChangeWhileAReaderRunsIsNoticed() async throws {
        let url = try folder.add("a.pdf", Sample.pdf)
        let registry = DocumentRegistry([FakeReader(during: { try Data("%PDF-new".utf8).write(to: $0) })])
        await expectError(.changedWhileReading) { try await registry.open(url) }
    }

    @Test func thingsThatAreNotReadableFiles() async throws {
        let open = DocumentRegistry.standard.open
        let file = try folder.add("a.txt", "hi")
        let link = folder.url.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        await expectError(.symlink) { try await open(link) }
        await expectError(.folder) { try await open(folder.url) }
        await expectError(.notFound) { try await open(folder.url.appendingPathComponent("gone")) }
        await expectError(.unreadable) { try await open(URL(string: "https://example.com/a.txt")!) }
        let pipe = folder.url.appendingPathComponent("pipe")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        await expectError(.notAFile) { try await open(pipe) }
        if getuid() != 0 {
            #expect(chmod(file.path, 0) == 0)
            await expectError(.unreadable) { try await open(file) }
        }
    }

    /// A sparse file: big on paper, nothing on disk.
    @Test func aLargeFileIsHashedButNotLoaded() async throws {
        let url = try folder.add("big.txt", String(repeating: "a", count: 5000))
        #expect(truncate(url.path, off_t(TextDocumentReader.largestFile + 1)) == 0)
        await expectError(.tooLarge(limit: TextDocumentReader.largestFile)) { try await DocumentRegistry.standard.open(url) }
        #expect(try DocumentFile(reading: url).size == TextDocumentReader.largestFile + 1)
    }

    @Test func textThatTurnsBinaryIsATypedError() async throws {
        let url = try folder.add("a.txt", Data(repeating: 0x61, count: 5000) + Data([0xFF, 0]))
        await expectError(.notText) { try await DocumentRegistry.standard.open(url) }
    }

    // MARK: Text passages

    func read(_ name: String, _ text: String) async throws -> [Passage] {
        try await DocumentRegistry.standard.open(folder.add(name, text)).passagesForPerson
    }

    @Test func passagesJoinBackIntoTheFile() async throws {
        let texts = [
            "One\n\nTwo\nmore\n\n\nThree", "\n\n  lead\r\n\r\nnext\r\n", "---\ntags: [a]\n\nb: 1\n---\nBody\n\nEnd\n",
            "---\nnot front matter\n\nx", "```\na\n\nb\n```\n\nafter", "😀e\u{301}\n\n\u{301}x", "no newline",
        ]
        for name in ["a.md", "a.txt", "a.py"] {
            for text in texts {
                let passages = try await read(name, text)
                #expect(Data(passages.map(\.text).joined().utf8) == Data(text.utf8))
                #expect(try await read(name, text) == passages)
            }
        }
        #expect(try await read("a.md", "").isEmpty)
        #expect(try await read("a.md", "\n \n").isEmpty)
    }

    @Test func notesSplitAtBlankLines() async throws {
        let passages = try await read("a.md", "---\nk: v\n---\n# T\n\nPara\nmore\n\n```\na\n\nb\n```\n\nEnd")
        #expect(passages.map(\.id) == ["t1#1", "t1#2", "t1#3", "t1#4", "t1#5"])
        #expect(passages.map(\.place) == ["Lines 1–3", "Line 4", "Lines 6–7", "Lines 9–13", "Line 15"])
    }

    @Test func functionsStayWhole() async throws {
        let passages = try await read("a.swift", "func a() {\n    b()\n\n    c()\n\n}\n\nfunc d() {}\n")
        #expect(passages.map(\.place) == ["Lines 1–6", "Line 8"])
    }

    @Test func utf16AndMarksAreDecoded() async throws {
        let wide = try folder.add("a.txt", Data([0xFF, 0xFE]) + "Hé 😀".data(using: .utf16LittleEndian)!)
        #expect(try await DocumentRegistry.standard.open(wide).passagesForPerson.map(\.text) == ["Hé 😀"])
        let marked = try folder.add("b.txt", Data(TextDecoding.utf8Mark) + Data("Hi".utf8))
        #expect(try await DocumentRegistry.standard.open(marked).passagesForPerson.map(\.text) == ["Hi"])
    }

    // MARK: Leaving out

    @Test func leftOutPassagesNeverReachTheAI() async throws {
        let opened = try await DocumentRegistry([FakeReader()]).open(folder.add("scope.txt", Sample.pdf))
        let marks = LeaveOut(ids: ["p1#2"], sourceHash: opened.file.hash)
        #expect(try opened.passagesForAI(leaving: marks).map(\.id) == ["p1#1", "p2#1"])
        #expect(try opened.textForAI(leaving: marks) == "Scope\nTerms")
        #expect(try opened.areasToCover(leaving: marks) == [PassageArea(page: 1, x: 0, y: 0.5, width: 1, height: 0.1)])
        #expect(try opened.textForAI(leaving: .nothing) == "Scope\nFees\nTerms")
        #expect(opened.passagesForPerson.count == 3)
    }

    @Test func marksThatDoNotFitAreRefused() async throws {
        let opened = try await DocumentRegistry([FakeReader()]).open(folder.add("a.pdf", Sample.pdf))
        let hash = opened.file.hash
        #expect(throws: DocumentError.changedSinceMarked) { try opened.textForAI(leaving: LeaveOut(ids: ["p1#2"], sourceHash: "old")) }
        #expect(throws: DocumentError.markedPassageMissing) { try opened.textForAI(leaving: LeaveOut(ids: ["p9#1"], sourceHash: hash)) }
        #expect(throws: DocumentError.cannotCoverPicture) { try opened.areasToCover(leaving: LeaveOut(ids: ["p2#1"], sourceHash: hash)) }
        #expect(try opened.passagesForAI(leaving: LeaveOut(ids: [], sourceHash: "old")).count == 3)
        // With no PDF reader the marks can't be found, so nothing is shared.
        let nameOnly = try await DocumentRegistry.standard.open(opened.file.url)
        #expect(nameOnly.isNameOnly)
        #expect(nameOnly.passagesForPerson.map(\.text) == ["a.pdf (pdf, \(Sample.pdf.count) bytes)"])
        #expect(throws: DocumentError.markedPassageMissing) { try nameOnly.textForAI(leaving: LeaveOut(ids: ["p1#2"], sourceHash: hash)) }
    }

    /// An id is a position. If other words turn up there, the mark must not
    /// move to them without a word.
    @Test func aMarkHoldsTheWordsItWasMadeFor() async throws {
        let url = try folder.add("a.pdf", Sample.pdf)
        func open(_ text: String, id: String = "p1#1") async throws -> OpenedDocument {
            try await DocumentRegistry([FakeReader(passages: [
                Passage(id: id, text: text, place: ""), Passage(id: "p2#1", text: "Terms", place: ""),
            ])]).open(url)
        }
        let before = try await open("Fees 4,000")
        try #require(before.passagesForPerson.count == 2)
        let mark = before.passagesForPerson[0].mark
        #expect(mark.hasPrefix("p1#1.") && Passage.isValid(id: mark))
        let marks = LeaveOut(ids: [mark], sourceHash: before.file.hash)
        #expect(try before.textForAI(leaving: marks) == "Terms")
        #expect(marks.leavesOut(before.passagesForPerson[0]) && !marks.leavesOut(before.passagesForPerson[1]))

        let after = try await open("Scope")
        #expect(throws: DocumentError.markedPassageMissing) { try after.textForAI(leaving: marks) }

        // Marks from before the hash hold for words from the file itself, but
        // not for words Vision found.
        let old = LeaveOut(ids: ["p1#1"], sourceHash: before.file.hash)
        #expect(try before.textForAI(leaving: old) == "Terms")
        for id in ["i1#1", "r1#1"] {
            let read = try await open("Fees 4,000", id: id)
            #expect(throws: DocumentError.markedPassageMissing) {
                try read.textForAI(leaving: LeaveOut(ids: [id], sourceHash: read.file.hash))
            }
            let mark = try #require(read.passagesForPerson.first).mark
            #expect(try read.textForAI(leaving: LeaveOut(ids: [mark], sourceHash: read.file.hash)) == "Terms")
        }
    }

    // MARK: Registry

    @Test func theLastReaderForAFormatWins() async throws {
        let late = FakeReader(formats: [.pdf, .csv], passages: [Passage(id: "x1#1", text: "late", place: "")])
        let registry = DocumentRegistry.standard.adding(FakeReader(), late)
        #expect(try await registry.open(folder.add("a.pdf", Sample.pdf)).passagesForPerson.map(\.text) == ["late"])
        #expect(try await registry.open(folder.add("a.csv", "a,b")).passagesForPerson.map(\.text) == ["late"])
        #expect(try await registry.open(folder.add("a.md", "hi")).passagesForPerson.map(\.text) == ["hi"])
    }

    @Test func badAreasAreRefused() async throws {
        let url = try folder.add("a.pdf", Sample.pdf)
        func open(_ area: PassageArea) async throws -> OpenedDocument {
            try await DocumentRegistry([FakeReader(passages: [Passage(id: "p1#1", text: "x", place: "", areas: [area])])]).open(url)
        }
        let bad: [(Int, Double, Double, Double, Double)] = [
            (0, 0, 0, 1, 1), (1, -0.1, 0, 0.5, 0.5), (1, 0, -0.1, 0.5, 0.5), (1, 0, 0, 0, 1), (1, 0, 0, 1, 0), (1, 0.5, 0, -0.1, 1),
            (1, 0.6, 0, 0.5, 1), (1, 0, 0.6, 1, 0.5), (1, 0, 0, 612, 792), (1, .nan, 0, 1, 1), (1, 0, 0, .nan, 1), (1, 0, 0, 1, .infinity),
        ]
        for (page, x, y, width, height) in bad {
            await expectError(.invalidPassages) { try await open(PassageArea(page: page, x: x, y: y, width: width, height: height)) }
        }
        // Whole page, and a sum that rounds to just over 1.
        _ = try await open(PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1))
        _ = try await open(PassageArea(page: 1, x: 0.7, y: 0.1, width: 0.1 + 0.2, height: 0.9))
    }

    @Test func badPassageIdsAreRefused() async throws {
        let url = try folder.add("a.pdf", Sample.pdf)
        for ids in [["p1#1", "p1#1"], ["p1,2"], [""], ["p 1"]] {
            let reader = FakeReader(passages: ids.map { Passage(id: $0, text: "x", place: "") })
            await expectError(.invalidPassages) { try await DocumentRegistry([reader]).open(url) }
        }
    }
}
