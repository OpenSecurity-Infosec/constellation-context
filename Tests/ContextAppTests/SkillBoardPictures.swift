import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import Foundation
import SwiftUI
import Testing

/// Pictures of a skill's page (board 42) and of the list over a tag (board
/// 43). Opt-in with CONTEXT_BOARD_DIR, see `boardPicture`.
@MainActor
@Suite(.serialized) struct SkillBoardPictures {
    private func onTheBoard(_ run: () async throws -> Void) async rethrows {
        let (size, theme) = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            ContextSettings.shared.fontSize = size
            ContextSettings.shared.colorTheme = theme
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        try await run()
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board42() async throws {
        try await onTheBoard {
            let bench = try await SkillBench { root in
                try SampleFiles.write(Data(SkillBench.report.utf8), "Skills/client-report/SKILL.md", in: root)
                try SampleFiles.write(Data(SkillBench.words.utf8), "Skills/severity-words/SKILL.md", in: root)
                try SampleFiles.word("Skills/client-report/report-template.docx", in: root)
                try SampleFiles.write(Data("# Halden example\n".utf8), "Skills/client-report/halden-example.md", in: root)
                for name in ["Halden report", "Larkspur summary", "Birch retest"] { try SampleFiles.write(Data("# \(name)\n".utf8), "Clients/\(name).md", in: root) }
            }
            defer { bench.end() }
            try bench.used("client-report", "Clients/Birch retest.md", by: "servitor", daysAgo: 10)
            try bench.used("client-report", "Clients/Halden report.md", by: "claude-code", daysAgo: 1)
            try bench.used("client-report", "Clients/Larkspur summary.md", by: "claude-code", daysAgo: 0)
            let window = bench.desk.window
            window.setFrame(NSRect(x: 100, y: 100, width: 1180, height: 760), display: true)
            window.appearance = ContextTheme.appearance(for: .navy)
            window.backgroundColor = ContextTheme.editorBackground
            let page = try await bench.open("client-report")
            await page.put(in: try #require(page.card?.copies.first))
            #expect(page.problem == nil, "\(page.problem ?? "")")
            // The window's own page looks again when it comes forward.
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            window.orderFront(nil)
            try await Task.sleep(for: .seconds(2))
            try boardPicture(window, 42)

            // The same page in its other states, for looking at.
            try bench.write("client-report/SKILL.md", SkillBench.report.replacingOccurrences(of: "Worst first.", with: "Worst first, always."), in: bench.claude)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            try await Task.sleep(for: .seconds(1))
            try boardPicture(window, 142)
            bench.desk.model.editing = true
            try await Task.sleep(for: .seconds(1))
            try boardPicture(window, 144)
            bench.desk.model.editing = false
            ContextSettings.shared.fontSize = 22
            ContextTheme.themeChanged()
            try await Task.sleep(for: .seconds(1))
            try boardPicture(window, 145)
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func theTwoTextsSideBySide() async throws {
        try await onTheBoard {
            let bench = try await SkillBench { try SampleFiles.write(Data(SkillBench.report.utf8), "Skills/client-report/SKILL.md", in: $0) }
            defer { bench.end() }
            let page = try await bench.open("client-report")
            await page.put(in: try #require(page.card?.copies.first))
            try bench.write("client-report/SKILL.md", SkillBench.report.replacingOccurrences(of: "Worst first.", with: "Worst first, always."), in: bench.claude)
            await page.look()
            await page.showMe(try #require(page.card?.copies.first))
            let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = ContextTheme.appearance(for: .navy)
            window.contentView = NSHostingView(rootView: SkillCompare(model: page, choice: try #require(page.choice)))
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .seconds(1))
            try boardPicture(window, 143)
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board43() async throws {
        try await onTheBoard {
            let bench = try await TagBench("# Birch retest\nBirch \u{00B7} \n\nthree fixed, one still open\nreset link now dies after 15 min, tested twice\nguest wifi still reaches the admin page", before: [NoteTableExtension()])
            defer { bench.end() }
            let window = bench.desk.controller.window
            window.setFrame(NSRect(x: 100, y: 100, width: 1180, height: 760), display: true)
            bench.desk.pump(0.3)
            bench.tv.setSelectedRange(NSRange(location: ("# Birch retest\nBirch \u{00B7} " as NSString).length, length: 0))
            try await bench.open("#ret")
            try await bench.until("the count") { bench.list.list.counts["retest"] == "in 6 notes" }
            bench.desk.pump(0.5)
            try boardPicture(window, 43)
            // One skill left out: what the note looks like then.
            try bench.key(48, "\t")
            bench.type(" #report")
            try await bench.until("the list") { bench.list.isOpen }
            bench.click(skill: 0)
            bench.desk.pump(0.5)
            try boardPicture(window, 146)
        }
    }
}
