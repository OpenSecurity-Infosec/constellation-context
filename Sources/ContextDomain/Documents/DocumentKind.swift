import Foundation

/// What a file is, in the broadest sense. The search index stores these raw
/// values, so never rename one.
public enum DocumentKind: String, Codable, Sendable, CaseIterable {
    case note, text, code, image, pdf, word, table, board, other
}

/// The exact format behind a kind. A reader claims formats, not kinds,
/// because one kind can need several readers: SQLite and CSV are both tables.
public enum DocumentFormat: String, Codable, Sendable, CaseIterable {
    case markdown, plainText, sourceCode
    case png, jpeg, gif, webp, heic, tiff
    case pdf, docx
    case sqlite, csv, tsv
    /// Excalidraw's own JSON file.
    case excalidraw
    /// Obsidian's `Name.excalidraw.md`.
    case excalidrawMarkdown
    case unknown

    public var kind: DocumentKind {
        switch self {
        case .markdown: .note
        case .plainText: .text
        case .sourceCode: .code
        case .png, .jpeg, .gif, .webp, .heic, .tiff: .image
        case .pdf: .pdf
        case .docx: .word
        case .sqlite, .csv, .tsv: .table
        case .excalidraw, .excalidrawMarkdown: .board
        case .unknown: .other
        }
    }
}

/// Languages that open in code mode. Other source files open as plain text.
public enum CodeLanguage: String, Codable, Sendable, CaseIterable {
    case json, typescript, tsx, javascript, swift, python, yaml, shell

    static func named(_ name: String) -> CodeLanguage? {
        if [".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile"].contains(name) { return .shell }
        return switch (name as NSString).pathExtension {
        case "json": .json
        case "ts", "mts", "cts": .typescript
        case "tsx": .tsx
        case "js", "mjs", "cjs", "jsx": .javascript
        case "swift": .swift
        case "py", "pyi": .python
        case "yaml", "yml": .yaml
        case "sh", "bash", "zsh", "command": .shell
        default: nil
        }
    }

    /// Reads `#!/bin/sh`, `#!/usr/bin/env python3` and `#!/usr/bin/env -S A=1 node --x`.
    static func shebang(_ text: String) -> CodeLanguage? {
        guard text.hasPrefix("#!") else { return nil }
        let line = text.dropFirst(2).prefix { !$0.isNewline }
        var words = line.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        guard var program = words.popFirst().map({ ($0 as NSString).lastPathComponent }) else { return nil }
        if program == "env" {
            guard let next = words.first(where: { !$0.hasPrefix("-") && !$0.contains("=") }) else { return nil }
            program = (next as NSString).lastPathComponent
        }
        // python3.12 → python
        while let last = program.last, last.isNumber || last == "." { program.removeLast() }
        return switch program {
        case "sh", "bash", "zsh", "dash", "ksh": .shell
        case "python": .python
        case "node": .javascript
        case "deno", "bun", "ts-node", "tsx": .typescript
        case "swift": .swift
        default: nil
        }
    }
}
