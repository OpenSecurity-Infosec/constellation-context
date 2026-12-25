import Compression
import ContextDomain
import ContextDocuments
import Foundation
import Testing

/// A temp folder, removed when the test ends. Files are dated in the past,
/// so a write by the reader would show up as a new modification date.
final class WordFolder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ctx-word-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func add(_ name: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        return file
    }
}

/// Builds zips in memory, with knobs for hostile entries.
enum ZipBuilder {
    struct Entry {
        var name: String
        var data: Data
        var method = 8
        var flags = 0
        var declaredUncompressed: Int?
        var declaredChecksum: UInt32?
        var corruptPayload = false
    }

    static func deflate(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let plain = [UInt8](data)
        var encoded = [UInt8](repeating: 0, count: plain.count + plain.count / 2 + 65_536)
        let count = encoded.withUnsafeMutableBufferPointer { destination in
            plain.withUnsafeBufferPointer { source in
                compression_encode_buffer(
                    destination.baseAddress!, destination.count,
                    source.baseAddress!, plain.count, nil, COMPRESSION_ZLIB)
            }
        }
        return Data(encoded.prefix(count))
    }

    /// Written again here, so the tests don't trust the code they test.
    private static let crcTable: [UInt32] = (0..<256).map { byte in
        var value = UInt32(byte)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }
    static func checksum(_ data: Data) -> UInt32 {
        var value = UInt32.max
        crcTable.withUnsafeBufferPointer { table in
            for byte in [UInt8](data) { value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
        }
        return ~value
    }

    static func pack(_ fields: [(Int, Int)]) -> Data {
        var data = Data()
        for (value, width) in fields {
            for byte in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
        }
        return data
    }

    static func build(_ entries: [Entry]) -> Data {
        var out = Data(), directory = Data()
        for entry in entries {
            let payload: Data = entry.method == 8 ? deflate(entry.data) : entry.data
            let stored = entry.corruptPayload ? Data(repeating: 0xFF, count: payload.count) : payload
            let name = Data(entry.name.utf8)
            let common = pack([
                (20, 2), (entry.flags, 2), (entry.method, 2), (0, 4),
                (Int(entry.declaredChecksum ?? checksum(entry.data)), 4), (stored.count, 4),
                (entry.declaredUncompressed ?? entry.data.count, 4), (name.count, 2), (0, 2),
            ])
            directory.append(pack([(0x0201_4B50, 4), (20, 2)]))
            directory.append(common)
            directory.append(pack([(0, 2), (0, 2), (0, 2), (0, 4), (out.count, 4)]))
            directory.append(name)
            out.append(pack([(0x0403_4B50, 4)]))
            out.append(common)
            out.append(name)
            out.append(stored)
        }
        let start = out.count
        out.append(directory)
        out.append(pack([(0x0605_4B50, 4), (0, 2), (0, 2), (entries.count, 2), (entries.count, 2)]))
        out.append(pack([(directory.count, 4), (start, 4), (0, 2)]))
        return out
    }
}

/// The parts of a made-up Word file. Every part listed is also named in the
/// document's relationships, with its file name without ".xml" as the id.
enum Docx {
    static let namespaces = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
    xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math" \
    xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
    xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape" \
    xmlns:v="urn:schemas-microsoft-com:vml" xmlns:x="urn:made-up"
    """
    static let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    static func part(_ root: String, _ body: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:\(root) \(namespaces)>\(body)</w:\(root)>"
    }
    static func document(_ body: String) -> String { part("document", "<w:body>\(body)</w:body>") }
    static func p(_ content: String) -> String { "<w:p>\(content)</w:p>" }
    static func r(_ text: String, _ properties: String = "") -> String {
        "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")<w:t xml:space=\"preserve\">\(text)</w:t></w:r>"
    }
    static func textBox(_ content: String) -> String {
        "<w:drawing><wp:inline><wp:docPr id=\"1\" name=\"a\"/><a:graphic><a:graphicData uri=\"u\"><wps:wsp><wps:txbx>"
            + "<w:txbxContent>\(content)</w:txbxContent></wps:txbx></wps:wsp></a:graphicData></a:graphic></wp:inline></w:drawing>"
    }
    static func mark(_ type: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(type)\"/></w:r>" }
    static func code(_ text: String) -> String { "<w:r><w:instrText>\(text)</w:instrText></w:r>" }

    static func relationships(_ lines: [(id: String, type: String, target: String)]) -> Data {
        Data(("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + lines.map { "<Relationship Id=\"\($0.id)\" Type=\"\(types)\($0.type)\" Target=\"\($0.target)\"/>" }.joined()
            + "</Relationships>").utf8)
    }

    static func entries(_ document: Data, _ parts: [(name: String, xml: Data)], main: String = "word/document.xml") -> [ZipBuilder.Entry] {
        let lines = parts.map { part in
            let id = String(part.name.dropLast(4))
            return (id: id, type: String(id.prefix { !$0.isNumber }), target: part.name)
        }
        return [
            .init(name: "[Content_Types].xml", data: Data("<Types/>".utf8), method: 0),
            .init(name: "_rels/.rels", data: relationships([("rId1", "officeDocument", main)])),
            .init(name: "word/_rels/document.xml.rels", data: relationships(lines)),
            .init(name: "word/document.xml", data: document),
        ] + parts.map { .init(name: "word/\($0.name)", data: $0.xml) }
    }

    static func file(_ body: String, _ parts: [(String, String)] = []) -> Data {
        ZipBuilder.build(entries(Data(document(body).utf8), parts.map { ($0.0, Data($0.1.utf8)) }))
    }
}

func openWord(_ data: Data, name: String = "sample.docx") async throws -> OpenedDocument {
    let folder = try WordFolder()
    return try await DocumentRegistry.standard.adding(WordReader()).open(folder.add(name, data))
}

/// The text an AI would get.
func wordText(_ body: String, _ parts: [(String, String)] = []) async throws -> String {
    try await openWord(Docx.file(body, parts)).textForAI(leaving: .nothing)
}

func expectWordError(_ error: DocumentError, _ data: Data, _ location: SourceLocation = #_sourceLocation) async {
    await #expect(throws: error, sourceLocation: location) { _ = try await openWord(data) }
}
