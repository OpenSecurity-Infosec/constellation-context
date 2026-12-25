import Foundation

/// Decides what a file is. The bytes come first; the name only chooses
/// between things that are all text.
public enum DocumentRecognizer {
    public static let headSize = 4096

    public struct Recognition: Equatable, Sendable {
        public let format: DocumentFormat
        /// Set only for `.sourceCode`.
        public let language: CodeLanguage?
        public var kind: DocumentKind { format.kind }

        init(_ format: DocumentFormat, _ language: CodeLanguage? = nil) {
            self.format = format
            self.language = language
        }
    }

    /// Reads a few kilobytes and no more, so it is cheap enough for lists.
    public static func recognize(_ url: URL) throws -> Recognition {
        try recognize(ReadOnlyFile(url))
    }

    static func recognize(_ file: ReadOnlyFile) throws -> Recognition {
        let head = try file.bytes(at: 0, count: min(headSize, file.size))
        return try recognize(name: file.url.lastPathComponent, head: head, isWhole: head.count == file.size) {
            try ZipDirectory.holds($0, in: file)
        }
    }

    /// - Parameters:
    ///   - isWhole: `head` is the entire file, so nothing was cut off.
    ///   - zipHolds: looks a name up in the zip's table of contents, which
    ///     sits at the end of the file, out of reach of `head`.
    static func recognize(
        name: String, head: Data, isWhole: Bool, zipHolds: (String) throws -> Bool
    ) rethrows -> Recognition {
        let name = name.lowercased()
        let bytes = [UInt8](head)

        if isPDF(bytes, name: name) { return Recognition(.pdf) }
        if bytes.starts(with: Array("SQLite format 3\0".utf8)) { return Recognition(.sqlite) }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return Recognition(try zipHolds("word/document.xml") ? .docx : .unknown)
        }
        if let image = image(bytes) { return Recognition(image) }
        guard let text = TextDecoding.head(bytes, isWhole: isWhole) else { return Recognition(.unknown) }
        return recognize(name: name, text: text)
    }

    private static func recognize(name: String, text: String) -> Recognition {
        switch ExcalidrawHead.isDrawing(text) {
        case true?: return Recognition(.excalidraw)
        // `type` can sit past the part we read. Then the name decides.
        case nil where name.hasSuffix(".excalidraw"): return Recognition(.excalidraw)
        default: break
        }
        let ext = (name as NSString).pathExtension
        if ext == "md" || ext == "markdown" {
            let keys = frontMatterKeys(text)
            // `Plan.excalidraw.md` is also what the companion of
            // `Plan.excalidraw` is called. A companion is a note.
            let isBoard = keys.contains("excalidraw-plugin")
                || (name.hasSuffix(".excalidraw.md") && !keys.contains("source_hash"))
            return Recognition(isBoard ? .excalidrawMarkdown : .markdown)
        }
        if let language = CodeLanguage.named(name) { return Recognition(.sourceCode, language) }
        if ext == "csv" { return Recognition(.csv) }
        if ext == "tsv" { return Recognition(.tsv) }
        if let language = CodeLanguage.shebang(text) { return Recognition(.sourceCode, language) }
        return Recognition(.plainText)
    }

    private static func isPDF(_ bytes: [UInt8], name: String) -> Bool {
        let mark = Array("%PDF-".utf8)
        if bytes.starts(with: mark) || bytes.starts(with: TextDecoding.utf8Mark + mark) { return true }
        // Some writers put junk before the header, and PDF apps accept it
        // that starts within the first 1024 bytes. Only believe it when the name agrees,
        // or any text that mentions "%PDF-" would count.
        return name.hasSuffix(".pdf") && Data(bytes.prefix(1023 + mark.count)).range(of: Data(mark)) != nil
    }

    private static func image(_ bytes: [UInt8]) -> DocumentFormat? {
        func at(_ offset: Int, _ text: String) -> Bool { bytes.dropFirst(offset).starts(with: Array(text.utf8)) }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if at(0, "GIF87a") || at(0, "GIF89a") { return .gif }
        if at(0, "RIFF"), at(8, "WEBP") { return .webp }
        if at(0, "II*\0") || at(0, "MM\0*") { return .tiff }
        if at(4, "ftyp"), bytes.count >= 16 {
            // A list of four-letter brands: the main one at 8, the rest from 16.
            let length = bytes[0..<4].reduce(0) { $0 << 8 | Int($1) }
            let brands = ([8] + stride(from: 16, to: max(16, min(length, bytes.count) - 3), by: 4))
                .map { String(decoding: bytes[$0..<($0 + 4)], as: UTF8.self) }
            let heic: Set = ["heic", "heix", "heim", "heis", "hevc", "hevx"]
            if brands.contains(where: heic.contains) { return .heic }
        }
        return nil
    }

    private static func frontMatterKeys(_ text: String) -> Set<String> {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first == "---" else { return [] }
        return Set(lines.dropFirst().prefix { $0 != "---" && $0 != "..." }.compactMap { line in
            line.firstIndex(of: ":").map { String(line[..<$0]) }
        })
    }
}

/// Finds the top-level `type` of a JSON object that may be cut off.
enum ExcalidrawHead {
    /// Nil when the text is an object whose `type` was not reached.
    static func isDrawing(_ text: String) -> Bool? {
        let bytes = Array(text.utf8)
        guard let start = bytes.firstIndex(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }),
              bytes[start] == UInt8(ascii: "{") else { return false }
        var depth = 0
        var key: ArraySlice<UInt8>?
        var expectsKey = true
        var at = start
        while at < bytes.count {
            switch bytes[at] {
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { return false }
            case UInt8(ascii: ":") where depth == 1: expectsKey = false
            case UInt8(ascii: ",") where depth == 1: expectsKey = true
            case UInt8(ascii: "\""):
                let first = at + 1
                at = first
                while at < bytes.count, bytes[at] != UInt8(ascii: "\"") {
                    at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1
                }
                guard at < bytes.count else { return nil }
                guard depth == 1 else { break }
                if expectsKey {
                    key = bytes[first..<at]
                } else if key?.elementsEqual("type".utf8) == true {
                    return bytes[first..<at].elementsEqual("excalidraw".utf8)
                }
            default: break
            }
            at += 1
        }
        return nil
    }
}
