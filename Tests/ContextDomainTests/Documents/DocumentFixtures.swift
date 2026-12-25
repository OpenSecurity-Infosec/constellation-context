import Foundation
import Testing
@testable import ContextDomain

/// A temp folder, removed when the test ends.
final class DocumentFolder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ctx-documents-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// Dated in the past, so any write shows up as a new date.
    func add(_ name: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        return file
    }

    func add(_ name: String, _ text: String) throws -> URL { try add(name, Data(text.utf8)) }
}

enum Sample {
    static let pdf = Data("%PDF-1.7\n%\u{E2}\u{E3}\n1 0 obj\n<<>>\nendobj\n%%EOF\n".utf8)
    static let sqlite = Data("SQLite format 3\0".utf8) + Data(repeating: 0, count: 200)
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 16])
    static let gif = Data("GIF89a\u{1}\0".utf8)
    static let webp = Data("RIFF\u{4}\0\0\0WEBPVP8 ".utf8)
    static let tiff = Data([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0])
    static let bigTIFF = Data([0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8])
    static let heic = ftyp("mif1", ["mif1", "heic"])
    static let avif = ftyp("avif", ["avif", "mif1"])
    static let drawing = #"{"type":"excalidraw","version":2,"elements":[]}"#

    static func ftyp(_ main: String, _ others: [String]) -> Data {
        var body = Data("ftyp\(main)".utf8)
        body.append(Data([0, 0, 0, 0]))
        body.append(Data(others.joined().utf8))
        return Data([0, 0, 0, UInt8(body.count + 4)]) + body
    }

    static var word: Data { zip([("[Content_Types].xml", 5000), ("word/document.xml", 20)]) }

    /// A stored (uncompressed) zip with entries of the given sizes.
    static func zip(_ entries: [(name: String, size: Int)], comment: Data = Data()) -> Data {
        /// Little-endian numbers, each given with its width in bytes.
        func pack(_ fields: [(Int, Int)]) -> Data {
            var data = Data()
            for (value, width) in fields {
                for byte in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
            }
            return data
        }
        var out = Data(), directory = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let common = pack([(20, 2), (0, 2), (0, 2), (0, 4), (0, 4), (entry.size, 4), (entry.size, 4), (name.count, 2), (0, 2)])
            directory.append(pack([(0x0201_4B50, 4), (20, 2)]))
            directory.append(common)
            directory.append(pack([(0, 2), (0, 2), (0, 2), (0, 4), (out.count, 4)]))
            directory.append(name)
            out.append(pack([(0x0403_4B50, 4)]))
            out.append(common)
            out.append(name)
            out.append(Data(repeating: 0x20, count: entry.size))
        }
        let start = out.count
        out.append(directory)
        out.append(pack([(0x0605_4B50, 4), (0, 2), (0, 2), (entries.count, 2), (entries.count, 2)]))
        out.append(pack([(directory.count, 4), (start, 4), (comment.count, 2)]))
        out.append(comment)
        return out
    }
}

func expectError<T>(_ error: DocumentError, _ body: () async throws -> T, _ place: SourceLocation = #_sourceLocation) async {
    await #expect(throws: error, sourceLocation: place) { _ = try await body() }
}
