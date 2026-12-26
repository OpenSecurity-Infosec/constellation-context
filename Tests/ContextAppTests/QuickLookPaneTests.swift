import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import ImageIO
import Network
import QuickLookUI
import Testing

/// Files in a temp folder, removed when the test ends.
private final class PreviewFolder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ctx-quicklook-\(UUID().uuidString)", isDirectory: true)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func add(_ name: String, _ data: Data) throws -> DocumentFile {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return try DocumentFile(reading: file)
    }
}

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])

@MainActor
@Suite struct QuickLookPaneTests {
    @Test(arguments: [
        (true, "Word", "Open in Word"),
        (true, nil, "Open in Word"),
        (false, "Preview", "Open in Preview"),
        (false, "", "Open Externally"),
        (false, nil, "Open Externally"),
    ])
    func buttonTitles(isWord: Bool, defaultAppName: String?, expected: String) {
        #expect(QuickLookPane.title(isWord: isWord, defaultAppName: defaultAppName) == expected)
    }

    @Test func onlyListedKindsWithMatchingNamesArePreviewed() {
        for (name, format) in [("a.docx", .docx), ("A.PDF", .pdf), ("a.png", .png), ("a.jpg", .jpeg), ("a.jpeg", .jpeg),
                               ("a.gif", .gif), ("a.tif", .tiff), ("a.tiff", .tiff), ("a.heic", .heic)] as [(String, DocumentFormat)] {
            #expect(QuickLookPane.canPreview(name: name, format: format))
            // The same bytes under a name Quick Look would run.
            for ending in ["html", "svg", "webloc", "webarchive", "url", "txt", ""] {
                #expect(!QuickLookPane.canPreview(name: "a.\(ending)", format: format))
            }
        }
        for name in ["a.html", "a.svg", "a.webloc", "a.txt", "a.md", "a.eml", "a.rtf", "a.xlsx", "a.mov", "a.doc", "a", "a.docx", "a.pdf"] {
            for format in [DocumentFormat.unknown, .plainText, .sourceCode, .markdown] {
                #expect(!QuickLookPane.canPreview(name: name, format: format), "\(name)")
            }
        }
    }

    @Test func otherFilesShowNameKindAndSize() throws {
        #expect(QuickLookPane.summary(name: "a.webloc", kind: .other, size: 2000) == "WEBLOC file, 2 KB")
        #expect(QuickLookPane.summary(name: "a", kind: .other, size: 2000) == "File, 2 KB")
        #expect(QuickLookPane.summary(name: "a.docx", kind: .word, size: 2000) == "Word file, 2 KB")
        #expect(try QuickLookRepresentable(file: PreviewFolder().add("a.html", Data("<p>hi".utf8))) == nil)
    }

    @Test func theViewShowsTheGivenFileAndWritesNothing() throws {
        let folder = try PreviewFolder()
        let first = try #require(QuickLookRepresentable(file: folder.add("a.png", png)))
        let second = try #require(QuickLookRepresentable(file: folder.add("b.png", png)))
        let view = first.makeView()
        #expect((view.previewItem as? NSURL) == first.url as NSURL)
        second.show(on: view)
        #expect((view.previewItem as? NSURL) == second.url as NSURL)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["a.png", "b.png"])
    }
}

/// Opening a file must never call out. Each kind the pane previews is opened
/// in a real `QLPreviewView`, full of links to a server on this Mac that
/// counts who comes. A web page, which the pane refuses, proves the server
/// would notice.
///
/// How long is long enough depends on the Mac: in a full test run a slow one
/// can take twenty minutes to load a page. So the files stay open until web
/// pages opened after them have called, and no time decides.
@MainActor
@Suite(.serialized) struct QuickLookNetworkTests {
    @Test(.timeLimit(.minutes(240))) func noPreviewedKindCallsOut() async throws {
        let server = try CountingServer(), witness = try CountingServer()
        defer { server.stop(); witness.stop() }
        let link = "http://127.0.0.1:\(try await server.port())/"
        let folder = try PreviewFolder()

        // First the control: if this never calls, the rest proves nothing.
        try await loadPage("control", from: server, in: folder)
        // Another, so that nothing of the first is still on its way.
        try await loadPage("before", from: witness, in: folder)

        var files = [
            try folder.add("a.docx", Self.word(link + "docx/")),
            try folder.add("a.pdf", Self.pdf(link + "pdf/")),
        ]
        for (name, type) in [("a.png", "public.png"), ("a.jpg", "public.jpeg"), ("a.gif", "com.compuserve.gif"),
                             ("a.tiff", "public.tiff"), ("a.heic", "public.heic")] {
            files.append(try folder.add(name, Self.picture(type, link + name + "/")))
        }
        let before = server.asked
        var open: [Preview] = []
        defer { open.forEach { $0.close() } }
        for file in files {
            open.append(Preview(try #require(QuickLookRepresentable(file: file), "\(file.name)").url))
        }
        try await Task.sleep(for: .seconds(8))
        for round in 1...3 { try await loadPage("after \(round)", from: witness, in: folder) }
        #expect(server.asked == before, "a file called out")
    }

    /// Opens a web page and waits for it to ask for its picture.
    private func loadPage(_ name: String, from server: CountingServer, in folder: PreviewFolder) async throws {
        let port = try await server.port(), before = server.asked.count
        let page = try folder.add("\(name).html", Data("<img src=\"http://127.0.0.1:\(port)/control.png\">".utf8))
        #expect(QuickLookRepresentable(file: page) == nil)
        let preview = Preview(page.url), end = ContinuousClock.now + .seconds(180)
        defer { preview.close() }
        while server.asked.count == before, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(100)) }
        // Alone this takes a second. In a full run on some Macs (Cortex-02, macOS 26,
        // Intel) Quick Look stops starting web pages, for an hour or more. Then this
        // test can't prove anything, and it says so instead of holding up every
        // test that waits behind it.
        if server.asked.count == before {
            try Test.cancel("Quick Look did not load a web page (\(name)) within 3 minutes on this Mac, so a file that doesn't call out can't be told from one that can't")
        }
        try #require(server.asked.count > before, "Quick Look did not load a web page, so this test can't tell")
    }

    @MainActor private struct Preview {
        let window: NSWindow
        let view: QLPreviewView

        init(_ url: URL) {
            let frame = NSRect(x: 0, y: 0, width: 400, height: 400)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            view = QLPreviewView(frame: frame, style: .normal) ?? QLPreviewView()
            window.contentView = view
            window.orderBack(nil)
            view.previewItem = url as NSURL
        }

        func close() {
            view.close()
            window.close()
        }
    }

    /// Remote pictures both ways Word links them, a remote field and chunk.
    private static func word(_ link: String) -> Data {
        let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let open = "http://schemas.openxmlformats.org/"
        func picture(_ how: String) -> String {
            "<w:p><w:r><w:drawing><wp:inline><wp:extent cx=\"900000\" cy=\"900000\"/><wp:docPr id=\"1\" name=\"a\"/><a:graphic><a:graphicData uri=\"\(open)drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"1\" name=\"a\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:\(how)=\"rId1\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"900000\" cy=\"900000\"/></a:xfrm><a:prstGeom prst=\"rect\"/></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
        }
        let document = "<w:document xmlns:w=\"\(open)wordprocessingml/2006/main\" xmlns:r=\"\(types)\" xmlns:wp=\"\(open)drawingml/2006/wordprocessingDrawing\" xmlns:a=\"\(open)drawingml/2006/main\" xmlns:pic=\"\(open)drawingml/2006/picture\" xmlns:v=\"urn:schemas-microsoft-com:vml\"><w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p>\(picture("link"))\(picture("embed"))<w:p><w:r><w:pict><v:shape style=\"width:50pt;height:50pt\"><v:imagedata src=\"\(link)vml.png\"/></v:shape></w:pict></w:r></w:p><w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText>INCLUDEPICTURE \"\(link)field.png\"</w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p><w:altChunk r:id=\"rId2\"/></w:body></w:document>"
        func relationships(_ lines: String) -> String { "<Relationships xmlns=\"\(open)package/2006/relationships\">\(lines)</Relationships>" }
        return storedZip([
            ("[Content_Types].xml", "<Types xmlns=\"\(open)package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>"),
            ("_rels/.rels", relationships("<Relationship Id=\"r\" Type=\"\(types)/officeDocument\" Target=\"word/document.xml\"/>")),
            ("word/_rels/document.xml.rels", relationships("<Relationship Id=\"rId1\" Type=\"\(types)/image\" Target=\"\(link)picture.png\" TargetMode=\"External\"/><Relationship Id=\"rId2\" Type=\"\(types)/aFChunk\" Target=\"\(link)chunk.html\" TargetMode=\"External\"/>")),
            ("word/document.xml", document),
        ])
    }

    private static func storedZip(_ parts: [(String, String)]) -> Data {
        func pack(_ fields: [(Int, Int)]) -> Data {
            Data(fields.flatMap { value, width in (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } })
        }
        var out = Data(), directory = Data()
        for (name, text) in parts {
            let data = Data(text.utf8)
            var checksum = UInt32.max
            for byte in data {
                checksum ^= UInt32(byte)
                for _ in 0..<8 { checksum = checksum & 1 == 1 ? 0xEDB8_8320 ^ (checksum >> 1) : checksum >> 1 }
            }
            let common = pack([(20, 2), (0, 2), (0, 2), (0, 4), (Int(~checksum), 4), (data.count, 4), (data.count, 4), (name.utf8.count, 2), (0, 2)])
            directory += pack([(0x0201_4B50, 4), (20, 2)]) + common + pack([(0, 2), (0, 2), (0, 2), (0, 4), (out.count, 4)]) + Data(name.utf8)
            out += pack([(0x0403_4B50, 4)]) + common + Data(name.utf8) + data
        }
        return out + directory + pack([(0x0605_4B50, 4), (0, 4), (parts.count, 2), (parts.count, 2), (directory.count, 4), (out.count, 4), (0, 2)])
    }

    /// A page that asks for a web address when it opens, and a picture whose
    /// data is said to be elsewhere.
    private static func pdf(_ link: String) -> Data {
        let objects = [
            "<</Type/Catalog/Pages 2 0 R/OpenAction 5 0 R/AA<</O 5 0 R>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/AA<</O 5 0 R>>/Contents 4 0 R/Resources<</XObject<</I 6 0 R>>>>>>",
            "<</Length 32>>stream\nq 100 0 0 100 0 0 cm /I Do Q    \nendstream", "<</S/URI/URI(\(link)pdf-open)>>",
            "<</Type/XObject/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8/Length 0/F<</FS/URL/F(\(link)pdf-image)>>>>stream\n\nendstream",
        ]
        var text = "%PDF-1.7\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\(object) endobj\n"
        }
        let start = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        return Data((text + "trailer<</Size \(objects.count + 1)/Root 1 0 R>>\nstartxref\n\(start)\n%%EOF").utf8)
    }

    private static func picture(_ type: String, _ link: String) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        let words = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: "<img src=\"\(link)picture\">"]] as CFDictionary
        CGImageDestinationAddImage(destination, image, words)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

/// Listens on this Mac only, notes every connection and what it asked for, and
/// answers "not found".
private final class CountingServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ctx-quicklook-server")
    private var connections: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let number = connections.count
            connections.append("a connection")
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, _, _ in
                if let data { self?.connections[number] = String(decoding: data.prefix { $0 != 13 }, as: UTF8.self) }
                connection.send(
                    content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                    completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
    }

    var asked: [String] { queue.sync { connections } }

    func port() async throws -> UInt16 {
        for _ in 0..<6_000 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.featureUnsupported)
    }

    func stop() { listener.cancel() }
}
