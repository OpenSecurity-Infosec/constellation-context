import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Boards 37 and 38: the writer on a page. See `BoardPictures.swift`.
@MainActor
@Suite(.serialized) struct WriterBoardPictures {
    private static let text = """
    # What we found at Larkspur
    We spent two weeks inside Larkspur’s web app and VPN portal, and most of it held up. The team patches fast, and it shows.
    Two things didn’t hold up. The VPN portal tells anyone who asks which build it runs, and the password reset link never stops working. On their own, neither one is a crisis. Together,
    """ + String(repeating: "\n", count: 40) + "#report"

    /// The page as the board has it, with what each model says there.
    private func desk(models: [String]) throws -> WriterDesk {
        let w = try WriterDesk(Self.text, models: models, below: [WritingFocus(needs: { .init(everythingClear: false, noMotion: true) })]) { transport, _ in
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
        w.tv.setSelectedRange(NSRange(location: NSMaxRange((w.tv.string as NSString).range(of: "Together,")), length: 0))
        w.desk.type(" ", into: w.tv)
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
            for x in 250..<690 where (rep.colorAt(x: x, y: y)?.redComponent ?? 0) > 0.6 { light += 1 }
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
            #expect(w.tv.string == Self.text.replacingOccurrences(of: "Together,", with: "Together, "))
        }
    }

    // MARK: What it's writing from

    /// A vault of made-up notes with enough in it to fill every part.
    private static func fromVault() -> [String: String] {
        let summary = """
        We tested the booking site and the staff portal over ten days in October. Most of what we tried did not work, and that is the best thing we can say about a site this size. The team knows where its old parts are and keeps them away from the new ones.
        One thing worked too well. A staff login opened the test copy of the portal as well, and the test copy still held last year's bookings. Nobody had used it since spring. We could read every name in it within an hour of getting in, and nothing told anyone that we had.
        """
        let letter = """
        You asked us to look again at the four things we found in summer. Three of them are gone, and we could not bring them back in any way we know. The fourth is smaller than it was. The backup page no longer lists its files, but it still answers, and a page that answers tells people there is something to look for.
        """
        func times(_ text: String, _ count: Int) -> String { (0..<count).map { "\(text) That was day \($0 + 1)." }.joined(separator: "\n\n") }
        return [
            "Work/Autumn report, summary.md": "---\ntags: [report]\ntype: report\ndate: 2026-10-16\n---\n# Autumn report, summary\n\n" + times(summary, 7),
            "Work/Birch retest, letter.md": "---\ntags: [report]\ndate: 2026-11-20\n---\n# Birch retest, letter\n\n" + times(letter, 9),
            "Work/Call with Priya.md": "# Call with Priya\n\n#report #private\n\n" + letter,
            "Work/Larkspur draft 1.md": "---\ntags: [report]\nclient: Larkspur\n---\n# Larkspur draft 1\n\n" + writerProse("draft", 300),
            "Larkspur findings.base": "filters:\n  and:\n    - kind == \"finding\"\nviews:\n  - type: table\n    name: All\n    order: [file.name, severity, where]\n",
            "Findings/The portal says which build it runs.md": "---\nkind: finding\nclient: Larkspur\nseverity: medium\nwhere: VPN portal, sign-in page\n---\nThe sign-in page names its build in the page source and in a header, to anyone, before signing in. The number is the exact build, with the day it was made. We looked it up and found two published problems for it, both fixed in the build after. The help page and the error page say the same number. We asked for the page forty times from an address outside the office and were never slowed down. To end it, take the number out of the page and the header, and serve the error page from the front server.\n",
            "Findings/Old reset links still work.md": "---\nkind: finding\nclient: Larkspur\nseverity: high\nwhere: web app, password reset\n---\nA reset link from the first day of the test opened the account two weeks later, after two newer links had been used. It also worked in a browser that had never seen the site, and it asked for nothing but a new password. The person got no mail that it had happened. Links sent to an address the account no longer has work in the same way, so an old mailbox is enough. To end it, let a link work once and for an hour, drop the older ones when a new one is made, and send a mail when a password was changed.\n",
            "How I write.md": "---\ntype: voice\n---\n# How I write\n\nshort sentences, plain words, no throat-clearing\n\n- Say what happened first and what it means after.\n- One thought to a sentence. If there is an \"and\", look at it twice.\n- Never \"leverage\", \"robust\" or \"going forward\".\n- Praise what held up, by name, before what did not.\n- Numbers as digits, and only when somebody will act on them. \"Forty tries\" says less than \"40 tries in a minute\".\n- No list where two sentences do. A list is for steps, or for things of one kind.\n- Say who did it. \"We opened\", not \"it was possible to open\".\n- One example that happened is worth more than three that could.\n- Ask for one thing at the end, with a day. Never close with a summary of what was just said.\n- Leave out: in order to, it should be noted, as mentioned, moving forward, at this time, please do not hesitate.\n- A heading is something you would say aloud. \"What we found\", not \"Findings overview\".\n",
            "Skills/client-report/SKILL.md": "---\nname: client-report\ndescription: How we write a client report.\nmetadata:\n  context-tags: \"report\"\n---\nLead with what held up. Then the findings, the worst first, each as one paragraph: what we did, what happened, what it lets somebody do, and how to end it.\n\nNo severity numbers in the summary. Say \"high\" or \"medium\" and why.\n\nThe summary is one page. It says what we were asked to look at, for how long, and what a reader who stops there has to know. Two findings that make one way in are told together, as one story, and get one fix.\n\nEach finding has the same four parts, in this order, without headings: what we did, in the past tense; what happened, with the one thing that shows it; what somebody could do with that, in their business and not in ours; and the smallest change that ends it.\n\nName the team, never a person. Thank them for one thing they did during the test. If something was fixed before the report went out, say so in the finding and leave the finding in.\n\nEnd with the day we look again, and what we need from them for that.\n",
        ]
    }

    private func fromDesk() async throws -> WriterFromDesk {
        let text = Self.text.replacingOccurrences(of: "# What we", with: "---\nclient: Larkspur\ntags: [report]\n---\n# What we") + "\n\n![[Larkspur findings.base]]\n"
        let d = try await WriterFromDesk(text, Self.fromVault(), size: boardWindowSize, below: [WritingFocus(needs: { .init(everythingClear: false, noMotion: true) })], after: [NoteTableExtension()]) { early in
            early.ledger.wrote(writerProse("draft", 300), in: nil)
            early.transport.reply = { _, _ in "they’re a way in: look up the build, find one old reset email, and you’re signed in as somebody else." }
        }
        d.desk.controller.window.appearance = NSAppearance(named: .darkAqua)
        d.desk.controller.chrome.pointer(nil, height: boardWindowSize.height)
        d.tv.setSelectedRange(NSRange(location: NSMaxRange((d.tv.string as NSString).range(of: "Together,")), length: 0))
        d.desk.type(" ", into: d.tv)
        try await d.ask()
        try await d.until("words") { d.shown != nil }
        return d
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board39() async throws {
        try await onTheBoard {
            let d = try await fromDesk()
            defer { d.end() }
            #expect(d.leftOut == ["Call with Priya": "it’s tagged #private", "Larkspur draft 1": "an AI wrote most of it"], "\(d.leftOut)")
            #expect(Set(d.from.plan.picks.map(\.kind)) == [.page, .fact, .voice, .skill])
            d.writer.openPanel()
            useBoardLook()
            d.desk.pump(0.3)
            _ = try boardPicture(d.desk.controller.window, 39)
            #expect(d.writer.panel.isOpen && !d.writer.ghost.isHidden)
            // The whole prompt, which no board draws.
            d.writer.panel.close()
            d.writer.panel.open(readingAll: true)
            d.desk.pump(0.3)
            _ = try boardPicture(d.desk.controller.window, 439)
        }
    }

    /// The same at the owner's text size.
    @Test(.enabled(if: boardPicturesEnabled)) func board39Large() async throws {
        try await onTheBoard {
            ContextSettings.shared.fontSize = 22
            let d = try await fromDesk()
            defer { d.end() }
            d.writer.openPanel()
            ContextSettings.shared.colorTheme = .navy
            ContextTheme.themeChanged()
            d.desk.pump(0.3)
            _ = try boardPicture(d.desk.controller.window, 339)
            #expect(d.writer.panel.isOpen && !d.writer.ghost.isHidden)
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
            #expect(w.tv.string == Self.text.replacingOccurrences(of: "Together,", with: "Together, "))
        }
    }
}
