import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Boards 37 and 38: the writer on a page. See `BoardPictures.swift`.
@MainActor
@Suite(.serialized) struct WriterBoardPictures {
    private static let text = """
    What we found at Larkspur
    We spent two weeks inside Larkspur’s web app and VPN portal, and most of it held up. The team patches fast, and it shows.
    Two things didn’t hold up. The VPN portal tells anyone who asks which build it runs, and the password reset link never stops working. On their own, neither one is a crisis. Together,\u{20}
    """

    /// The page as the board has it, with what each model says there.
    private func desk(models: [String]) throws -> WriterDesk {
        let w = try WriterDesk(Self.text, models: models) { transport, _ in
            transport.reply = { model, _ in
                switch model {
                case "claude-opus-5-6": "they chain: the version tells an attacker which reset flow to expect, and an old link does the rest."
                case "gpt-6.1-terra": "they give an outsider everything needed to take over an account without ever guessing a password."
                default: "they’re a way in: look up the build, find one old reset email, and you’re signed in as somebody else."
                }
            }
            transport.delay = { [400, 1_100, 900][$0 % 3] }
        }
        let window = w.desk.controller.window
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        w.desk.controller.chrome.pointer(nil, height: boardWindowSize.height)
        w.desk.pump(0.2)
        w.tv.setSelectedRange(NSRange(location: (w.tv.string as NSString).length, length: 0))
        // One word into a sentence it speaks only when asked: ⌥\.
        w.tv.keyDown(with: w.key(42, "\\", flags: .option))
        return w
    }

    private func onTheBoard(_ body: () async throws -> Void) async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        useBoardLook()
        try await body()
    }

    /// Again just before the picture: another test can have changed the look
    /// while this one waited.
    private func useBoardLook() {
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (18, .navy)
        ContextTheme.themeChanged()
    }

    /// The page's own words are in the picture, not only what lies over them.
    private func expectTitle(in picture: URL) throws {
        let rep = try #require(NSBitmapImageRep(data: Data(contentsOf: picture)))
        var light = 0
        for y in 100..<135 {
            for x in 270..<710 where (rep.colorAt(x: x, y: y)?.redComponent ?? 0) > 0.6 { light += 1 }
        }
        #expect(light > 500, "the title is not drawn")
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board37() async throws {
        try await onTheBoard {
            let w = try desk(models: ["muse-ember-1.1"])
            defer { w.close() }
            await w.until("shown") { w.shown?.hasPrefix("they’re a way in") == true }
            useBoardLook()
            try expectTitle(in: boardPicture(w.desk.controller.window, 37))
            #expect(!w.ext.ghost.isHidden && w.ext.strip.isHidden)
            #expect(w.tv.string == Self.text)
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board38() async throws {
        try await onTheBoard {
            let w = try desk(models: ["muse-ember-1.1", "claude-opus-5-6", "gpt-6.1-terra"])
            defer { w.close() }
            await w.until("the first") { w.shown != nil }
            w.tv.keyDown(with: w.key(48, "\t", flags: .control))
            await w.until("all three") { w.ext.suggester?.choices.count == 3 }
            w.ext.strip.onChoose?("claude-opus-5-6")
            useBoardLook()
            try expectTitle(in: boardPicture(w.desk.controller.window, 38))
            #expect(w.shown?.hasPrefix("they chain") == true && !w.ext.strip.isHidden)
            #expect(w.tv.string == Self.text)
        }
    }
}
