import AppKit
import ContextAI
@testable import ContextApp
@testable import ContextAutomation
@testable import ContextDocuments
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import CoreText
import CryptoKit
import Foundation
import Testing

private struct PictureReader: DocumentReader {
    let formats: Set<DocumentFormat> = [.png]
    func passages(of file: DocumentFile) async throws -> [Passage] {
        [Passage(id: "p1#1", text: "VPN portal", place: "Page 1", areas: [PassageArea(page: 1, x: 0.05, y: 0.05, width: 0.3, height: 0.08)])]
    }
}

/// The Library with a pack in it, made the way a person makes one: notes by
/// Workspace commands, files put in the vault, all of it made up.
@MainActor
final class PackDesk {
    let files: FileDesk
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("pack-\(UUID().uuidString)"))
    var id: LibraryItemID?
    var path = ""
    private let before = PackEnvironment.current

    var library: LibraryModel { files.model }
    var workspace: Workspace { files.workspace }
    var pack: PackModel { PackModel.of(library) }

    init(tags: [String: [String]] = [:]) throws {
        files = try FileDesk { root in
            for folder in ["Files", "Boards"] {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
        }
        // Another suite may have emptied or filled the table.
        LibraryKindViews.table[.pack] = nil
        PackFeature.register()
        // Time limits have their own tests. Here a busy Mac must not trip them.
        var limits = HandoverLimits()
        (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
        // Pictures can't be read on an Intel Mac, so a made-up reader does.
        let maker = HandoverMaker(registry: .context.adding(PictureReader()), limits: limits, abandoned: AbandonedWork())
        var env = PackEnvironment()
        env.assembler = PackAssembler(maker: maker) { tag, _, _ in tags[tag] ?? [] }
        env.pasteboard = { [pasteboard] in pasteboard }
        env.client = { ModelClient(apiKey: "made-up", transport: AskTap(reply: "")) }
        env.mayCopy = { _, _ in Issue.record("nobody asks"); return false }
        env.askPages = { _, _, _ in Issue.record("nobody asks"); return nil }
        env.openSettings = {}
        PackEnvironment.current = env
    }

    func end() {
        files.end()
        PackEnvironment.current = before
        pasteboard.releaseGlobally()
    }

    func put(_ data: Data, _ path: String) throws { try SampleFiles.write(data, path, in: files.vault.root) }
    func put(_ text: String, _ path: String) throws { try put(Data(text.utf8), path) }

    /// A note as Context makes it, in Scratch. Answers its path.
    @discardableResult
    func note(_ text: String, named name: String? = nil) throws -> String {
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: text)) else { throw WorkspaceError.noSuchNote }
        if let name { try workspace.apply(.renameNote(.scratch, id: id, name: name)) }
        return try #require(files.model.basePath(of: .note(.scratch, id)))
    }

    /// Opens a pack made by a command, and waits until it is counted.
    func open(_ manifest: PackManifest, name: String = "Larkspur") async throws {
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: manifest.writing(into: "# \(name)\n"))) else { throw WorkspaceError.noSuchNote }
        try workspace.apply(.renameNote(.scratch, id: id, name: name))
        try await open(.note(.scratch, id))
    }

    func open(_ id: LibraryItemID) async throws {
        self.id = id
        library.selection = id
        path = try #require(library.basePath(of: id))
        try await counted()
    }

    /// Until the screen shows the numbers for the text as it is now.
    func counted() async throws {
        try await files.until("the pack is counted") { [self] in
            pack.id == id && pack.text == library.text && !pack.isLooking && (pack.seen != nil || pack.trouble != nil)
        }
    }

    /// What an AI is sent, from the engine and not from the screen.
    func engine(_ app: ClientApp = .unknown, agent: String? = nil) async throws -> PackResult {
        try await PackEnvironment.current.assembler.assemble(packPath: path, context: PackEnvironment.current.context(workspace, app: app, agent: agent))
    }

    func file() throws -> String { try String(contentsOf: files.url(path), encoding: .utf8) }
    func undo() { library.editor.window?.undoManager?.undo() }

    /// Everything of the made-up engagement on the board.
    func larkspur() async throws -> PackManifest {
        let findings = "# Larkspur findings\n\n" + (1...24).map { "- F-\($0): the VPN portal still answers on the old build, seen on host lk-\($0)." }.joined(separator: "\n") + "\n"
        let notes = try (1...7).map { try note("# VPN note \($0)\n\nThe portal login page number \($0) runs 9.1.4. #vpn\n\n" + String(repeating: "Checked again on Monday, nothing moved. ", count: 30), named: "VPN note \($0)") }
        taggedNotes = notes
        try put(Self.portal(), "Files/VPN portal.png")
        try put(Self.pdf(["Scope", "Out of scope", "Fees", "Fee table", "Signatures"]), "Files/Statement of work.pdf")
        // The person blacked out a part of the fees in "What the AI reads".
        let work = try await DocumentRegistry.context.open(files.url("Files/Statement of work.pdf"))
        let fees = try #require(work.passagesForPerson.first { $0.text.contains("Clause 4.6") })
        let hash = SHA256.hash(data: try Data(contentsOf: files.url("Files/Statement of work.pdf"))).map { String(format: "%02x", $0) }.joined()
        try put("---\nsource: Statement of work.pdf\nsource_hash: \(hash)\nleave_out:\n  - \"\(fees.mark)\"\n---\n", "Files/Statement of work.pdf.md")
        try put(Self.network, "Boards/Larkspur network.excalidraw")
        try SampleFiles.database("Files/hosts.sqlite", in: files.vault.root)
        return PackManifest(items: [
            .note(path: try note(findings)),
            .file(path: "Files/VPN portal.png", pages: nil, wordsOnly: false),
            .file(path: "Files/Statement of work.pdf", pages: [3, 4], wordsOnly: false),
            .board(path: "Boards/Larkspur network.excalidraw", region: nil),
            .table(path: "Files/hosts.sqlite", query: nil),
            .tag("#vpn", limit: 7),
        ], clientData: true, allowedAIs: ["servitor", "claude-code", "local-model"])
    }

    private(set) var taggedNotes: [String] = []

    /// Boxes joined by lines, one of them red.
    static let network: Data = {
        func box(_ id: String, _ x: Int, _ y: Int, _ colour: String = "#1e1e1e") -> String {
            SampleBoards.box(id, x, y, order: "a" + id).replacingOccurrences(of: "\"strokeColor\":\"#1e1e1e\"", with: "\"strokeColor\":\"\(colour)\"")
        }
        func line(_ id: String, from x: Int, _ y: Int, _ dx: Int, _ dy: Int, _ colour: String = "#1e1e1e") -> String {
            ##"{"id":"\##(id)","type":"arrow","x":\##(x),"y":\##(y),"width":\##(abs(dx)),"height":\##(abs(dy)),"points":[[0,0],[\##(dx),\##(dy)]],"seed":3,"version":2,"versionNonce":4,"updated":1,"index":"b\##(id)","isDeleted":false,"strokeColor":"\##(colour)","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":2,"roughness":1,"opacity":100,"angle":0,"groupIds":[],"boundElements":null,"endArrowhead":"arrow","startArrowhead":null}"##
        }
        return Data(SampleBoards.json([
            box("1", 60, 170), SampleBoards.words("w1", "Internet", 90, 192, order: "c1"),
            box("2", 330, 90), SampleBoards.words("w2", "VPN portal", 350, 112, order: "c2"),
            box("3", 600, 170, "#e03131"), SampleBoards.words("w3", "Jump box", 630, 192, order: "c3"),
            box("4", 330, 300), SampleBoards.words("w4", "Mail", 380, 322, order: "c4"),
            box("5", 600, 340), SampleBoards.words("w5", "Payroll", 640, 362, order: "c5"),
            line("6", from: 215, 195, 110, -60), line("7", from: 485, 130, 110, 60, "#e03131"),
            line("8", from: 215, 215, 110, 105), line("9", from: 675, 245, 0, 90, "#e03131"),
        ]).utf8)
    }()

    static func portal() -> Data {
        picture(CGSize(width: 1_024, height: 640)) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.91, green: 0.93, blue: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1_024, height: 640))
            ctx.setFillColor(CGColor(srgbRed: 0.14, green: 0.31, blue: 0.48, alpha: 1)); ctx.fill(CGRect(x: 0, y: 530, width: 1_024, height: 110))
            ctx.fill(CGRect(x: 260, y: 170, width: 500, height: 70))
            ctx.setFillColor(CGColor(srgbRed: 0.66, green: 0.7, blue: 0.75, alpha: 1))
            ctx.fill(CGRect(x: 260, y: 380, width: 500, height: 50)); ctx.fill(CGRect(x: 260, y: 290, width: 500, height: 50))
        }
    }

    private static func picture(_ size: CGSize, _ draw: (CGContext) -> Void) -> Data {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        draw(ctx)
        return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    }

    /// A page for each heading, full of lines.
    static func pdf(_ headings: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        func line(_ text: String, _ size: CGFloat, _ y: CGFloat) {
            ctx.textPosition = CGPoint(x: 60, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)])), ctx)
        }
        for (page, heading) in headings.enumerated() {
            ctx.beginPDFPage(nil)
            line(heading, 26, 700)
            for row in 0..<12 {
                let y = 645 - CGFloat(row) * 48
                line("Clause \(page + 1).\(row + 1): Harbour Works provides one jump box and two accounts.", 15, y)
                // A clause of three lines, one paragraph to the reader.
                if row == 5 { for more in 1...2 { line("What it costs each day, and what comes on top of that when it runs late.", 15, y - CGFloat(more) * 17) } }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
