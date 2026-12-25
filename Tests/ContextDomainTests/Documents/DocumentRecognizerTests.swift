import Foundation
import Testing
@testable import ContextDomain

@Suite struct DocumentRecognizerTests {
    let folder: DocumentFolder
    init() throws { folder = try DocumentFolder() }

    func format(_ name: String, _ data: Data) throws -> DocumentFormat {
        try DocumentRecognizer.recognize(folder.add(name, data)).format
    }
    func format(_ name: String, _ text: String) throws -> DocumentFormat { try format(name, Data(text.utf8)) }
    func language(_ name: String, _ text: String) throws -> CodeLanguage? {
        try DocumentRecognizer.recognize(folder.add(name, text)).language
    }

    @Test func kindNamesAreFixedBecauseTheIndexStoresThem() {
        #expect(DocumentKind.allCases.map(\.rawValue) == ["note", "text", "code", "image", "pdf", "word", "table", "board", "other"])
    }

    @Test func aPDFNamedTxtIsAPDF() throws {
        let file = try folder.add("scope.txt", Sample.pdf)
        #expect(try DocumentRecognizer.recognize(file).kind == .pdf)
    }

    @Test func bytesWinOverEveryName() throws {
        for name in ["a.md", "a.json", "a", "a.docx"] {
            #expect(try format(name, Sample.pdf) == .pdf)
            #expect(try format(name, Sample.sqlite) == .sqlite)
            #expect(try format(name, Sample.word) == .docx)
            #expect(try format(name, Sample.png) == .png)
            #expect(try format(name, Sample.jpeg) == .jpeg)
            #expect(try format(name, Sample.gif) == .gif)
            #expect(try format(name, Sample.webp) == .webp)
            #expect(try format(name, Sample.heic) == .heic)
            #expect(try format(name, Sample.tiff) == .tiff)
            #expect(try format(name, Sample.bigTIFF) == .tiff)
            #expect(try format(name, Sample.drawing) == .excalidraw)
        }
        for name in ["a.pdf", "a.png", "a.sqlite", "a.docx"] { #expect(try format(name, "words") == .plainText) }
    }

    @Test func pdfHeaderAfterJunkNeedsTheName() throws {
        #expect(try format("a.pdf", Data([0, 1, 2]) + Sample.pdf) == .pdf)
        // The last place the header may start is byte 1023.
        #expect(try format("a.pdf", Data(repeating: 0, count: 1023) + Sample.pdf) == .pdf)
        #expect(try format("a.pdf", Data(repeating: 0, count: 1024) + Sample.pdf) == .unknown)
        #expect(try format("a.txt", "A file starts with %PDF-1.7") == .plainText)
    }

    @Test func unknownBytesAreOther() throws {
        #expect(try format("a.txt", Data([0, 1, 2, 3])) == .unknown)
        #expect(try format("a.txt", Data([0x63, 0x61, 0x66, 0xE9])) == .unknown) // Latin-1
        #expect(try format("a.avif", Sample.avif) == .unknown)
    }

    // MARK: Word

    @Test func wordNameSitsPastTheHead() throws {
        #expect(Sample.word.prefix(4096).range(of: Data("word/document.xml".utf8)) == nil)
        #expect(try format("a.zip", Sample.word) == .docx)
        #expect(try format("a.docx", Sample.zip([("word/document.xml", 9)], comment: Data("made by hand".utf8))) == .docx)
    }

    @Test func otherZipsAreNotWord() throws {
        #expect(try format("a.docx", Sample.zip([("xl/workbook.xml", 9)])) == .unknown)
        #expect(try format("a.docx", Sample.zip([("backup/word/document.xml", 9)])) == .unknown)
        #expect(try format("a.docx", Sample.zip([("word/document.xml", 0)])) == .unknown)
        #expect(try format("a.docx", Sample.zip([])) == .unknown)
        // The name only as content or in the comment.
        #expect(try format("a.docx", Sample.zip([("a", 9)], comment: Data("word/document.xml".utf8))) == .unknown)
    }

    /// Every truncation, and every byte of the tables turned to FF or 00,
    /// gives an answer instead of a crash.
    @Test func brokenZipsNeverCrash() throws {
        let zip = Sample.zip([("a", 3), ("word/document.xml", 5)])
        for count in 4..<zip.count {
            #expect(try format("cut", Data(zip.prefix(count))) == .unknown)
        }
        for at in 4..<zip.count {
            for value: UInt8 in [0, 0xFF] {
                var bad = zip
                bad[at] = value
                _ = try format("bad", bad)
            }
        }
    }

    // MARK: Text

    @Test func aCharacterCutByTheHeadIsStillText() throws {
        for character in ["é", "€", "😀"] {
            for lead in 4090...4096 {
                let text = String(repeating: "a", count: lead) + character + "end"
                #expect(try format("a.txt", text) == .plainText, "\(character) at \(lead)")
            }
        }
        // Cut the same way at the real end of a file, it is not valid.
        #expect(try format("a.txt", Data("abc€".utf8.dropLast())) == .unknown)
        #expect(try format("a.txt", Data(repeating: 0x80, count: 5000)) == .unknown)
    }

    @Test func utf16NeedsItsMark() throws {
        for (encoding, mark) in [(String.Encoding.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF])] as [(String.Encoding, [UInt8])] {
            for lead in 2044...2048 {
                let text = String(repeating: "a", count: lead) + "😀end"
                let bytes = try #require(text.data(using: encoding))
                #expect(try format("a.txt", Data(mark) + bytes) == .plainText)
                #expect(try format("a.txt", bytes) == .unknown)
            }
        }
    }

    @Test func anEmptyFileIsText() throws {
        for name in ["empty", "empty.pdf", "empty.docx", "empty.png"] {
            #expect(try DocumentRecognizer.recognize(folder.add(name, "")).kind == .text)
        }
        #expect(try format("New.md", "") == .markdown)
    }

    @Test func namesSortOutText() throws {
        #expect(try format("A.MD", "hi") == .markdown)
        #expect(try format("a.csv", "a,b") == .csv)
        #expect(try format("a.tsv", "a\tb") == .tsv)
        #expect(try format("a.log", "hi") == .plainText)
        #expect(try format("a.swift", Data(TextDecoding.utf8Mark) + Data("let a = 1".utf8)) == .sourceCode)
    }

    @Test func languages() throws {
        let names: [String: CodeLanguage] = [
            "a.json": .json, "a.ts": .typescript, "a.tsx": .tsx, "a.js": .javascript, "a.swift": .swift,
            "a.py": .python, "a.yml": .yaml, "a.sh": .shell, ".zshrc": .shell,
        ]
        for (name, expected) in names { #expect(try language(name, "x") == expected) }
        let shebangs: [String: CodeLanguage?] = [
            "#!/bin/sh\n": .shell, "#! /bin/zsh -f\n": .shell, "#!/usr/bin/env python3\n": .python,
            "#!/usr/bin/python3.12\r\n": .python, "#!/usr/bin/env -S A=1 node --x\n": .javascript,
            "#!/usr/bin/swift": .swift, "#!\n": nil, "#!/usr/bin/env\n": nil, "#!/usr/bin/perl\n": nil, "x\n#!/bin/sh": nil,
        ]
        for (text, expected) in shebangs { #expect(try language("script", text) == expected, "\(text)") }
        #expect(try language("a.py", "#!/bin/sh") == .python)
    }

    // MARK: Boards

    @Test func excalidrawJSON() throws {
        #expect(try format("a.json", #"{ "a": {"type":"x"}, "b":["type"], "type" : "excalidraw" }"#) == .excalidraw)
        #expect(try format("a.json", #"{"a":{"type":"excalidraw"}}"#) == .sourceCode)
        #expect(try format("a.json", #"{"a":"type","b":"excalidraw"}"#) == .sourceCode)
        #expect(try format("a.json", #"{"a":"\"type\":","type":"excalidrawlib"}"#) == .sourceCode)
        #expect(try format("a.json", #"["type","excalidraw"]"#) == .sourceCode)
        // `type` out of reach: the name decides.
        let long = #"{"elements":""# + String(repeating: "x", count: 5000) + #"","type":"excalidraw"}"#
        #expect(try format("a.excalidraw", long) == .excalidraw)
        #expect(try format("a.json", long) == .sourceCode)
    }

    @Test func excalidrawMarkdown() throws {
        #expect(try format("Plan.excalidraw.md", "# Drawing") == .excalidrawMarkdown)
        #expect(try format("Plan.md", "---\r\nexcalidraw-plugin: parsed\r\n---\r\n") == .excalidrawMarkdown)
        #expect(try format("Plan.md", "excalidraw-plugin: parsed") == .markdown)
        // The companion of Plan.excalidraw has the same name as a board.
        #expect(try format("Plan.excalidraw.md", "---\nsource: Plan.excalidraw\nsource_hash: 0\n---\n") == .markdown)
    }
}
