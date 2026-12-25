import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import Foundation
import PDFKit
import Testing

/// Pictures of the finder for boards 5 (recent), 6 (find) and 41 (kinds of
/// things for AIs). Opt-in with CONTEXT_BOARD_DIR, see `boardPicture`.
@MainActor
@Suite(.serialized) struct FinderBoardTests {
    /// A window like the board's: 1180 by 760, a page behind, the finder over it.
    private func page() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = ContextTheme.appearance(for: .navy)
        window.backgroundColor = ContextTheme.editorBackground
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
        let title = NSTextField(labelWithString: "Larkspur findings")
        title.font = NSFont.systemFont(ofSize: 36).fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 36) }
        title.textColor = ContextTheme.ink
        title.frame = NSRect(x: 270, y: 760 - 96 - 46, width: 600, height: 46)
        let body = NSTextField(wrappingLabelWithString: "Two of these chain together: the old VPN build leaks its version, and the reset link never expires. Lead the report with that.")
        body.font = .systemFont(ofSize: 18)
        body.textColor = ContextTheme.ink
        body.frame = NSRect(x: 270, y: 760 - 192 - 58, width: 640, height: 58)
        content.addSubview(title)
        content.addSubview(body)
        window.contentView = content
        window.orderFront(nil)
        return window
    }

    /// Text size 18 and navy, as the boards are drawn; put back at the end.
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

    /// The finder as it is drawn over the page, in the window itself: a
    /// child window is not part of a window's picture.
    private func show(_ finder: FinderController, over window: NSWindow, text: String, project: String? = nil, forMyAIs: Bool = false, mark: String?) async throws {
        finder.show(over: window, project: project, text: text)
        if forMyAIs { finder.model.setForMyAIs(true) }
        #expect(await finderWait { finder.model.isCurrent && finder.model.markedItem != nil })
        if let mark, let row = finder.model.rows.firstIndex(where: { $0.item?.name == mark }) { finder.model.mark(row) }
        let want = finder.model.markedItem?.path
        #expect(await finderWait { finder.model.preview?.path == want })
        // The scrim is the panel's; for the picture it is put in the window.
        let scrim = finder.scrim
        scrim.removeFromSuperview()
        scrim.frame = window.contentView?.bounds ?? .zero
        scrim.titleBar = 0
        window.contentView?.addSubview(scrim)
        scrim.layoutSubtreeIfNeeded()
        finder.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
    }

    private func time(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Double {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date())) ?? Date()
        let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        return Date().timeIntervalSince(at) / 86_400
    }

    /// The most recent weekday (1 is Sunday), two to six days back.
    private func back(to weekday: Int) -> Int {
        let today = Calendar.current.component(.weekday, from: Date())
        let days = (today - weekday + 7) % 7
        return min(6, max(2, days == 0 ? 7 : days))
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board05() async throws {
        try await onTheBoard {
            let vault = try FinderVault()
            defer { vault.finish() }
            let note = "---\nperson: [Priya, Tom, Ada]\n---\n# Larkspur kickoff\n\nPriya, Tom and Ada on the call\n\nstart Jan 11, two weeks\n\nweb app + VPN portal, **not** payroll\n\ntests after 8pm only\n\nreport to Priya, not the board\n\nwho owns the jump box? ask Tom\n"
            try vault.write("Scratch/Larkspur findings.md", "# Larkspur findings\n\nTwo of these chain together.\n", daysAgo: time(0, 9, 40) < 0 ? 0 : time(0, 9, 40))
            try vault.write("Projects/Larkspur/check-hosts.ts", "export const hosts = ['lk-jump-01']\n", daysAgo: max(0, time(0, 9, 12)))
            try vault.write("Projects/Larkspur/Larkspur network.md", "# Larkspur network\n\nVPN portal to jump box\n", daysAgo: time(1, 16, 55))
            try vault.write("Projects/Larkspur/Larkspur kickoff.md", note, daysAgo: time(1, 16, 30))
            try vault.write("Projects/Larkspur/Statement of work.pdf", "%PDF-1.4\n\u{0C}Statement of work\u{0C}2. Scope\u{0C}3. Access\nLarkspur will provide one jump box.", daysAgo: time(1, 14, 5))
            try vault.write("Projects/Larkspur/VPN portal.png", "not a picture", daysAgo: time(back(to: 3), 11, 0))
            try vault.write("Projects/Larkspur/hosts.sqlite", "hosts: lk-jump-01\n", daysAgo: time(back(to: 2), 15, 0))
            try vault.write("Scratch/Fernhill call script.md", "# Fernhill call script\n\nHello.\n", daysAgo: time(back(to: 2), 9, 0))
            await vault.start()
            let window = page()
            defer { window.orderOut(nil) }
            let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
            finder.staysOpen()
            defer { finder.close() }
            try await show(finder, over: window, text: "", mark: "Larkspur kickoff")
            try boardPicture(window, 5)
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board06() async throws {
        try await onTheBoard {
            let vault = try FinderVault(registry: .context)
            defer { vault.finish() }
            try vault.write("Projects/Larkspur/Larkspur kickoff.md", "# Larkspur kickoff\n\nwho owns the jump box? ask Tom\n", daysAgo: 1)
            try vault.write("Projects/Larkspur/Statement of work.pdf", pdf: Self.pages(["Statement of work", "2. Scope\nThe web app and the portal.", "3. Access\nLarkspur will provide one jump box in the DMZ and two standard user accounts by January 8.\nTesting takes place between 8 PM and 6 AM Pacific. Payroll systems are out of scope.\nTom Reyes is the contact for access."] + (4...9).map { "Appendix \($0)" }), daysAgo: 1)
            try vault.write("Projects/Larkspur/Larkspur network.md", "# Larkspur network\n\nVPN portal -> Jump box\n", daysAgo: 1)
            try vault.write("Projects/Larkspur/hosts.sqlite", "hosts: lk-jump-01\n", daysAgo: Double(back(to: 2)))
            try vault.write("Projects/Larkspur/VPN portal.png", "Connect through the jump host\n", daysAgo: Double(back(to: 3)))
            await vault.start()
            let window = page()
            defer { window.orderOut(nil) }
            let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
            finder.staysOpen()
            defer { finder.close() }
            try await show(finder, over: window, text: "jump box", project: "Larkspur", mark: "Statement of work.pdf")
            try boardPicture(window, 6)
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board41() async throws {
        try await onTheBoard {
            let vault = try FinderVault()
            defer { vault.finish() }
            try vault.write("Skills/client-report/SKILL.md", "# client-report\n\nWrite a client report the way we do it: lead with what it means, then the findings. Use for reports, retests and summaries.\n\n#report #retest\n")
            try vault.write("Skills/severity-words/SKILL.md", "# severity-words\n\nThe words for a report: critical, high, medium. #findings\n")
            try vault.write("Voice/How I write.md", "---\ntype: voice\n---\n# How I write\n\nShort report sentences.\n")
            try vault.write("Prompts/Ask for the missing evidence.md", "---\ntype: prompt\n---\n# Ask for the missing evidence\n\nBefore the report goes out.\n")
            try vault.write("Projects/Larkspur/AGENTS.md", "# AGENTS.md, constellation-context\n\nRead the report first.\n")
            try vault.write("Packs/Larkspur.md", "---\ntype: pack\n---\n# Larkspur\n\n7 things for the report.\n")
            await vault.start()
            let window = page()
            defer { window.orderOut(nil) }
            let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
            finder.staysOpen()
            defer { finder.close() }
            try await show(finder, over: window, text: "report", forMyAIs: true, mark: "client-report")
            try boardPicture(window, 41)
        }
    }


    /// A real PDF, one page for each text (an empty text is a blank page).
    static func pages(_ texts: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for text in texts {
            context.beginPDFPage(nil)
            if !text.isEmpty {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
                    .draw(in: NSRect(x: 72, y: 72, width: 468, height: 648))
                NSGraphicsContext.restoreGraphicsState()
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    @Test func thePageCountIsTheFilesNotThePagesWithText() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Five pages; the second and the fourth have nothing on them.
        let file = folder.appendingPathComponent("scan.pdf")
        try Self.pages(["Statement of work", "", "Larkspur will provide one jump box.", "", "Signed"]).write(to: file)
        #expect(PDFDocument(url: file)?.pageCount == 5)
        let row = await FinderModel.rows(for: PersonAnswer(hits: [finderHit("scan.pdf", title: nil, kind: .pdf)], terms: ["x"])).compactMap(\.item)
        let preview = await FinderPreview.load(try #require(row.first), vaultRoot: folder, registry: .context, terms: ["jump box"])
        #expect(preview.detail.hasPrefix("Page 3 of 5  ·"), "\(preview.detail)")
        // A reader that cannot say how many pages there are claims no total.
        try Data("%PDF-1.4\n\u{0C}One\u{0C}Two\u{0C}A jump box here".utf8).write(to: folder.appendingPathComponent("fake.pdf"))
        let fake = await FinderModel.rows(for: PersonAnswer(hits: [finderHit("fake.pdf", title: nil, kind: .pdf)], terms: ["x"])).compactMap(\.item)
        let unsure = await FinderPreview.load(try #require(fake.first), vaultRoot: folder, registry: .standard.adding(PagesReader()), terms: ["jump box"])
        #expect(unsure.detail.hasPrefix("Page 3  ·") || unsure.detail == "Page 3", "\(unsure.detail)")
    }

    @Test func theListRestsTwelvePointsBelowTheSearchLine() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        for name in ["a", "b", "c"] { try vault.write("Scratch/\(name).md", "# Larch \(name)\n") }
        await vault.start()
        let window = page()
        defer { window.orderOut(nil) }
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
        finder.staysOpen()
        defer { finder.close() }
        try await show(finder, over: window, text: "", mark: nil)
        let view = finder.view
        // Row 0 is the first day: 12 below the line under the field.
        let top = view.convert(view.table.rect(ofRow: 0), from: view.table).minY
        #expect(abs(top - (FinderView.top + 1 + 12)) <= 0.5, "the first day starts at \(top), 12 below the line")
        finder.model.mark(1)
        view.layoutSubtreeIfNeeded()
        #expect(view.convert(view.table.rect(ofRow: 0), from: view.table).minY == top)
    }

    // MARK: Behavior

    @Test func thePanelIsWhereTheBoardDrawsItAndFillsASmallWindow() {
        // 1180 by 760 with a 28 high title bar: 110 from the left, 76 from the top of the window.
        let card = FinderController.card(in: NSSize(width: 1180, height: 732), titleBar: 28)
        #expect(card == NSRect(x: 110, y: 48, width: 960, height: 610))
        #expect(card.minY + 28 == 76)
        // Too small for it: all of the area.
        for size in [NSSize(width: 900, height: 700), NSSize(width: 1180, height: 600)] {
            #expect(FinderController.card(in: size, titleBar: 28) == NSRect(origin: .zero, size: size))
        }
    }

    @Test func theTitleBarStaysTheWindowsAndAClickOnThePageCloses() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# Larch\n")
        await vault.start()
        let window = page()
        defer { window.orderOut(nil) }
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
        finder.staysOpen()
        finder.show(over: window)
        #expect(finder.panel.frame.maxY <= window.contentLayoutRect.maxY + window.frame.minY + 0.5, "the buttons are never covered")
        #expect(finder.panel.frame.width == window.frame.width)
        finder.scrim.frame.size = finder.panel.frame.size
        finder.scrim.layoutSubtreeIfNeeded()
        // On the panel itself nothing closes.
        let inside = NSPoint(x: finder.scrim.cardFrame.midX, y: finder.scrim.cardFrame.midY)
        #expect(finder.scrim.cardFrame.contains(inside))
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: finder.scrim.convert(NSPoint(x: 20, y: finder.scrim.bounds.height - 20), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: finder.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        finder.scrim.mouseDown(with: click)
        #expect(!finder.isOpen)
    }

    @Test func aSkillShowsOnlyWhatContextKnows() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-kinds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Skills/client-report"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("# client-report\n\nWrite a client report: lead with what it means.\n\n#report #retest\n".utf8)
            .write(to: folder.appendingPathComponent("Skills/client-report/SKILL.md"))
        let row = await FinderModel.rows(for: PersonAnswer(hits: [finderHit("Skills/client-report/SKILL.md", title: "client-report", aiKind: .skill)], terms: ["x"])).compactMap(\.item)
        let preview = await FinderPreview.load(try #require(row.first), vaultRoot: folder, registry: .standard, terms: [])
        #expect(preview.body == .kind(FinderKindFacts(summary: "Write a client report: lead with what it means.", tags: ["report", "retest"])))
        // No copy in another app, no use, no cost is claimed.
        guard case .kind(let facts) = preview.body else { return }
        #expect(facts.livesIn.map(\.name) == ["Context"])
    }
}
