import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// The lens over what the page draws itself: a table of notes, a board, the
/// properties and the links.
@MainActor
final class LensTableDesk {
    let t: TableDesk
    let tv: ContextTextView
    let ext: LensExtension
    let model: NoteTableModel
    let transport = WriterTransport()

    /// `files` are written before the page is opened.
    init(_ files: [String: String] = [:], page: String = TableDesk.page) async throws {
        t = try TableDesk(page)
        for (path, text) in files { try t.search.write(path, text) }
        await t.search.start()
        t.controller.window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 900), display: true)
        tv = try t.open()
        transport.reply = { _, page in lensAnswer(page) }
        let transport = transport
        ext = LensExtension(LensEnvironment(
            hasKey: { true },
            client: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport) },
            model: { "m" }, maxTokens: { nil }, privacy: { WriterExtension.privacy(for: $0) }, cache: LensCache(), rest: 0.05))
        // The page as the app makes it, with this lens in place of the live one.
        tv.install(tv.extensions.filter { !($0 is LensExtension) } + [ext], scroll: try #require(tv.enclosingScrollView))
        model = try await t.table(tv)
        await t.settle()
    }

    func close() { ext.close(); t.close() }

    func settle() async {
        #expect(await t.search.eventually(seconds: 120) { t.search.desk.pump(0.01); return ext.isResting && ext.ground?.isFull == true && !ext.isAsking }, "still")
    }

    var host: PageHost { get throws { try #require(t.part(tv).tables.first?.host) } }

    func open(_ lens: Lens, overRow row: Int = 0) async throws {
        #expect(ext.open() == nil)
        ext.choose(lens)
        try await hold(overRow: row)
    }

    func hold(overRow row: Int) async throws {
        let host = try host, metrics = try #require(host.key as? NoteTableMetrics), overlay = try #require(ext.overlay)
        let place = overlay.convert(NSPoint(x: 0, y: host.frame.minY + metrics.top + CGFloat(row) * metrics.row), from: tv)
        ext.move(to: NSPoint(x: overlay.glass.frame.minX, y: place.y))
        await settle()
    }

    func sight(_ name: String) -> LensSight? { ext.spots().first { $0.row?.path == "Findings/\(name).md" }?.sight }
    func cells(_ name: String) -> [String]? { if case .reading(let reading)? = sight(name) { reading.cells.map { $0.map(\.text).joined() } } else { nil } }
}

@MainActor
@Suite(.serialized) struct LensTableTests {
    @Test func theRowsOfADrawnTableAreRows() async throws {
        let d = try await LensTableDesk()
        defer { d.close() }
        try await d.open(.client)
        #expect(d.cells("VPN portal shows its version") == ["VPN portal shows its version indeed", "Medium", "Open", "Matt"])
        #expect(d.ext.spoken.contains("Password reset link never expires indeed, High, Open, Matt"))
        #expect(d.transport.bodies.contains { $0.contains("VPN portal shows its version") })
        // The page's own table is as it was, and so is its file.
        #expect(try d.t.read() == TableDesk.page && d.model.rows.count == 5)
        for lens in [Lens.source, .changed, .risky] {
            d.ext.choose(lens)
            await d.settle()
            #expect(d.ext.spoken.contains("Password reset link never expires"), "\(lens.name) is never empty")
        }
        d.ext.choose(.source)
        await d.settle()
        #expect(d.cells("Admin page reachable from guest Wi-Fi")?.last == "← a note in Findings")
    }

    @Test func theLensStandsWhereTheRowsStand() async throws {
        let d = try await LensTableDesk()
        defer { d.close() }
        try await d.open(.client)
        let host = try d.host, metrics = try #require(host.key as? NoteTableMetrics)
        for (index, row) in d.model.shown.enumerated() {
            guard let spot = d.ext.spots().first(where: { $0.row?.path == row.path }) else { continue }
            let cell = try #require(metrics.frame(of: .init(path: row.path, column: "severity"), in: d.model))
            #expect(spot.frame.minY == host.frame.minY + cell.minY && spot.frame.height == metrics.row, "\(index)")
            #expect(spot.row?.columns[2] == cell.minX && spot.row?.dots[1] != nil)
        }
    }

    /// A row's words are from another note, and that one is asked about.
    @Test func aRowOfAPrivateNoteIsNeitherSentNorShown() async throws {
        let mine = "---\nnumber: 2\nseverity: High\nstatus: Open\nprivate: true\n---\n# Tom sold the logins\n", pack = "---\nnumber: 3\nseverity: Low\ntype: pack\nclient_data: true\n---\n# Halden pack of data\n"
        let d = try await LensTableDesk(["Findings/Tom sold the logins.md": mine, "Findings/Halden pack of data.md": pack])
        defer { d.close() }
        #expect(d.model.rows.count == 7)
        try await d.open(.client)
        try await d.hold(overRow: 2)
        #expect(d.sight("Tom sold the logins") == .leftOut("Left out: a private note") || d.sight("Halden pack of data") == .leftOut("Left out: a private note"))
        for row in 0..<7 {
            try await d.hold(overRow: row)
            #expect(!d.ext.spoken.contains("sold") && !d.ext.spoken.contains("pack of data"))
        }
        d.ext.choose(.risky)
        await d.settle()
        #expect(!d.transport.bodies.isEmpty && !d.transport.bodies.contains { $0.contains("sold") || $0.contains("pack of data") })
    }

    /// Made private by another program after the lens looked: the last check
    /// is right before sending.
    @Test func aRowMadePrivateAtTheLastMomentIsNotSent() async throws {
        let d = try await LensTableDesk()
        defer { d.close() }
        #expect(d.ext.open() == nil)
        d.ext.choose(.source)
        await d.settle()
        for finding in TableDesk.findings { try d.t.search.write("Findings/\(finding.0).md", "---\nseverity: High\nprivate: true\n---\n# \(finding.0)\n") }
        d.ext.choose(.client)
        try await d.hold(overRow: 1)
        #expect(!d.transport.bodies.contains { body in TableDesk.findings.contains { body.contains($0.0) } })
        // The table sorts its rows again when it hears of the change, so the
        // lens goes where the row is by then.
        #expect(await d.t.search.eventually(seconds: 120) {
            guard let row = d.model.shown.firstIndex(where: { $0.path == "Findings/VPN portal shows its version.md" }) else { return false }
            try await d.hold(overRow: row)
            return d.sight("VPN portal shows its version") == .leftOut("Left out: a private note")
        })
        #expect(!d.transport.bodies.contains { body in TableDesk.findings.contains { body.contains($0.0) } })
    }

    /// The page's own line for the table is under a heading or a label that
    /// says it is for oneself, and so are the rows.
    @Test(arguments: ["## Private", "Internal notes:"]) func aTableInAPrivatePartIsNeitherSentNorShown(label: String) async throws {
        let d = try await LensTableDesk(page: TableDesk.front + "# Larkspur findings\n\n\(label)\n\n![[Findings.base]]\n\n## Fix\n\nThe box needs an update.\n")
        defer { d.close() }
        try await d.open(.client)
        #expect(d.ext.spots().contains { $0.sight == .leftOut("Left out: a note to yourself") && $0.frame.height > 0 } && d.ext.spots().allSatisfy { $0.row == nil })
        #expect(d.ext.spoken.contains("Left out: a note to yourself") && !d.ext.spoken.contains("Password reset"))
        d.ext.choose(.risky)
        await d.settle()
        #expect(d.sight("VPN portal shows its version").map { if case .reading(let reading) = $0 { reading.spoken.contains("A note to yourself.") } else { false } } == true)
        #expect(!d.transport.bodies.contains { body in TableDesk.findings.contains { body.contains($0.0) } })
    }

    /// The person writes the label while the request waits.
    @Test func aTableMadePrivateAtTheLastMomentIsNotSent() throws {
        let page = "# T\n\n![[Findings.base]]\n", line = try #require(LensPage.read(page).passages.last).hash
        #expect(LensGround.hasOpen([], tables: [line], in: page, titlesFirstLine: true))
        #expect(!LensGround.hasOpen([], tables: [line], in: "# T\n\n## Private\n\n![[Findings.base]]\n", titlesFirstLine: true))
    }

    /// Other words in one row move the columns of all of them.
    @Test func whatIsDrawnFollowsTheColumns() async throws {
        let d = try await LensTableDesk()
        defer { d.close() }
        try await d.open(.client)
        func drawn() throws -> [CGFloat] { try #require(d.ext.drawnLefts(ofRow: "Findings/VPN portal shows its version.md")) }
        func table() throws -> [CGFloat] {
            let metrics = try #require(try d.host.key as? NoteTableMetrics)
            return d.model.places(metrics).widths.reduce(into: [metrics.inset]) { $0.append(($0.last ?? 0) + $1) }.dropLast()
        }
        let before = try table()
        #expect(try drawn() == before)
        try d.t.search.write("Findings/Verbose error on login.md", "---\nnumber: 5\nseverity: Low\nstatus: Fixed\nowner: Priya Nair of Larkspur\n---\n# Verbose error on login\n\nSteps\n")
        #expect(await d.t.search.eventually(seconds: 120) { d.t.search.desk.pump(0.01); return (try? table()) != before }, "the columns move")
        await d.settle()
        #expect(try drawn() == table())
    }

    @Test func aBoardShowsThroughAndTheLensSaysSo() async throws {
        let d = try await LensTableDesk()
        defer { d.close() }
        d.model.look = .board
        defer { d.model.look = .table }
        await d.t.settle()
        try await d.open(.risky)
        #expect(d.ext.spots().contains { $0.isBoard && $0.sight == .through } && d.ext.model.said.contains("board"))
        #expect((d.ext.overlay?.glass.accessibilityValue() as? String)?.isEmpty == false)
        d.ext.choose(.client)
        await d.settle()
        #expect(d.ext.spots().contains { $0.isBoard && $0.sight == .leftOut("Left out: a board of notes") })
        #expect(!d.transport.bodies.contains { $0.contains("VPN portal") })
    }

    @Test func thePropertiesAndTheLinksAreNotForTheClient() async throws {
        let d = try await LensTableDesk()
        defer { d.close() }
        try await d.open(.client)
        let part = try d.t.part(d.tv)
        #expect(await d.t.search.eventually(seconds: 60) { d.t.search.desk.pump(0.01); return !part.linked.isHidden })
        for (host, why) in [(part.properties, "Left out: the note’s properties"), (part.linked, "Left out: the notes that link here")] {
            let overlay = try #require(d.ext.overlay)
            d.ext.move(to: NSPoint(x: overlay.glass.frame.minX, y: overlay.convert(host.frame.origin, from: d.tv).y - 40))
            await d.settle()
            #expect(d.ext.spots().contains { $0.sight == .leftOut(why) }, "\(why)")
            #expect(!d.ext.spoken.contains("Priya") && !d.ext.spoken.contains("kickoff"))
        }
        d.ext.choose(.source)
        await d.settle()
        #expect(d.ext.spots().contains { $0.sight == .through })
    }
}
