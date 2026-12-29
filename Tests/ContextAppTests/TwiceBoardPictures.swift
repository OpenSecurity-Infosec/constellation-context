import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Board 28: two changes by hand, and the rest of them drawn over the page.
/// See `BoardPictures.swift`. Part of the page's suite, which runs one test
/// after the other.
@MainActor
extension TwicePageTests {
    private func onTheBoard(_ theme: ColorTheme = .navy, size: Double = 18, _ body: @MainActor () async throws -> Void) async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (size, theme)
        ContextTheme.themeChanged()
        try await body()
    }

    private func desk(_ text: String, size: NSSize = boardWindowSize) throws -> TwiceDesk {
        let d = try TwiceDesk(text, size: size)
        d.desk.controller.window.appearance = NSAppearance(named: .darkAqua)
        d.desk.controller.chrome.pointer(nil, height: size.height)
        d.desk.pump(0.2)
        return d
    }

    private func save(_ d: TwiceDesk, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] else { return }
        d.desk.pump(0.3)
        let png = try #require(try windowPicture(d.desk.controller.window).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("twice-\(name).png"))
    }

    private static let calls = """
    # Call notes
    call priya dec 3 kickoff
    call tom dec 9 access
    call ada dec 10 retest
    call sam dec 11 script
    call tom dec 14 jump box
    call priya dec 15 hours
    call jo or jun dec 16
    call dana dec 17 budget
    call tom dec 18 report
    """

    @Test(.enabled(if: boardPicturesEnabled)) func board28() async throws {
        try await onTheBoard {
            let d = try desk(Self.calls)
            defer { d.close() }
            d.changeTwo()
            await d.offered()
            #expect(d.ext.model.question == "You changed two. Do these six the same way?")
            d.desk.pump(0.3)
            let url = try boardPicture(d.desk.controller.window, 28)
            #expect(FileManager.default.fileExists(atPath: url.path) && d.ext.offer != nil)
        }
    }

    /// Not a board: words, marks, dates, tables, long lines, a small window
    /// and other themes, to look at.
    @Test(.enabled(if: boardPicturesEnabled)) func otherSightsOfTheOffer() async throws {
        let words = "# Larkspur\nAsk the client today\nThe client pays on the 3rd\n\n## Later\nWhat the client wants is what the client gets, most of the time. Nobody asked the client about the portal, and nobody told Client what it costs. See `client.json` and [the client](https://example.com/client).\n\n- tell the client\n- the client’s portal\n\n| Who | What the client said |\n| --- | --- |\n| Priya | the client wants a second look at everything that was found before the end of the year, and the client pays |\n| Tom | the client is fine |\n"
        for (name, theme, size, text, window) in [("words", ColorTheme.navy, 18.0, words, boardWindowSize), ("words-large", .navy, 24, words, NSSize(width: 900, height: 900)), ("words-small", .paper, 15, words, NSSize(width: 560, height: 620)), ("words-narrow", .paper, 15, words, NSSize(width: 400, height: 620))] {
            try await onTheBoard(theme, size: size) {
                let d = try desk(text, size: window)
                defer { d.close() }
                d.change("Ask the client", "Ask the customer")
                d.change("The client", "The customer")
                await d.offered()
                try save(d, name)
            }
        }
        // In a table ⇥ goes on to the next cell: the button names no key.
        try await onTheBoard {
            let d = try desk("# People\n\n| Who | What |\n| --- | --- |\n| client one | asks |\n| client two | waits |\n| client three | pays |\n| client four | calls |\n")
            defer { d.close() }
            d.change("client one", "customer one")
            d.change("client two", "customer two")
            await d.offered()
            #expect(d.ext.model.key.isEmpty)
            try save(d, "table")
        }
        let dates = "# Plan\n- 3/14 kickoff\n- 3/20 access\n- 4/2 retest, or 4/9\n- 12/1 report\n- 13/45 what is this\n- add 1/2 cup\n- on 5/6 we start\n"
        let marks = "# Files\nopen notes.swift first\nthen main.swift\nlast.swift is last, after first.py\nand `done.swift` too\n"
        for (name, theme, text, changes) in [
            ("dates", ColorTheme.mocha, dates, [("3/14", "March 14"), ("3/20", "March 20")]),
            ("marks", .navy, marks, [("notes.swift", "`notes.swift`"), ("main.swift", "`main.swift`")]),
        ] {
            try await onTheBoard(theme) {
                let d = try desk(text)
                defer { d.close() }
                for (old, new) in changes { d.change(old, new) }
                await d.offered()
                try save(d, name)
            }
        }
        let lines = "# People\n- owner: Priya Nair\n- lead: Tom Reyes\n- sponsor: Ada Lin\n- access: Sam Ortiz, who has to be asked at least two days before anybody needs it, and never on a Friday\n- budget: Dana Cho\n"
        for (name, window) in [("lines", boardWindowSize), ("lines-small", NSSize(width: 520, height: 520))] {
            try await onTheBoard {
                let d = try desk(lines, size: window)
                defer { d.close() }
                d.change("owner: Priya", "**owner** Priya")
                d.change("lead: Tom", "**lead** Tom")
                await d.offered()
                try save(d, name)
            }
        }
    }
}
