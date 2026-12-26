import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import Foundation
import Testing

/// Pictures of the prompt box, opt-in: set CONTEXT_PROMPT_DIR to a folder.
/// They are for looking at; the checks are in PromptBoxTests.
@MainActor
@Suite(.serialized) struct PromptPicturesTests {
    nonisolated static let directory = ProcessInfo.processInfo.environment["CONTEXT_PROMPT_DIR"]

    private func wait(_ seconds: Double = 0.45) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func picture(_ window: NSWindow, _ name: String) throws {
        let dir = try #require(Self.directory)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        wait()
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let size = window.frame.size
        let source = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: source)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        source.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    private func scenes(_ size: NSSize, _ theme: ColorTheme, _ tag: String) async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = theme
        ContextTheme.themeChanged()
        let body = "Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nweb app + VPN portal, not payroll\ntests after 8pm only\nreport to Priya, not the board\nwho owns the jump box? ask Tom\n"
        let desk = try Desk(body, named: "Larkspur kickoff")
        defer { desk.close() }
        let tap = AskTap(reply: "ANSWER\nThe jump box is the machine your testers reach the portal from. Tom is the one to ask: he set it up, and nothing in this note says it moves.")
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        let window = desk.controller.window
        window.appearance = NSAppearance(named: theme == .paper ? .aqua : .darkAqua)
        window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: size), display: true)
        let view = try desk.overlayView()
        let box = desk.controller.prompt
        func settle() { desk.pump(0.3) }
        settle()

        view.setSelectedRange(NSRange(location: 0, length: 0))
        try picture(window, "\(tag)-1-rest")

        box.pointer(inBand: true)
        try picture(window, "\(tag)-2-faint")
        box.pointer(inBand: false)
        desk.pump(0.4)

        view.setSelectedRange((view.string as NSString).range(of: "Priya, Tom and Ada"))
        desk.controller.askAI()
        box.field.string = "who is on the call and who do I ask?"
        box.words = box.field.string
        box.field.didChangeText()
        try picture(window, "\(tag)-3-typing")

        tap.hold()
        box.send()
        try picture(window, "\(tag)-4-working")
        tap.release()
        for _ in 0..<4000 where box.isWorking { try? await Task.sleep(for: .milliseconds(20)) }
        try picture(window, "\(tag)-5-answer")

        box.close()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        tap.reply = "CHANGE\n" + #"{"summary":"Two weeks becomes three","changes":[{"find":"two weeks","replace":"three weeks","why":"asked"}]}"#
        desk.controller.askAI()
        box.field.string = "make it three weeks"
        box.words = box.field.string
        box.send()
        for _ in 0..<4000 {
            if case .held = box.outcome { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        await desk.settleHeld()
        try picture(window, "\(tag)-6-held")
    }

    @Test(.enabled(if: directory != nil)) func navyLarge() async throws { try await scenes(NSSize(width: 1180, height: 760), .navy, "navy-1180x760") }
    @Test(.enabled(if: directory != nil)) func navySmall() async throws { try await scenes(NSSize(width: 640, height: 480), .navy, "navy-640x480") }
    @Test(.enabled(if: directory != nil)) func paperLarge() async throws { try await scenes(NSSize(width: 1180, height: 760), .paper, "paper-1180x760") }
    @Test(.enabled(if: directory != nil)) func paperSmall() async throws { try await scenes(NSSize(width: 640, height: 480), .paper, "paper-640x480") }

    @Test(.enabled(if: directory != nil)) func privateNote() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let desk = try Desk("---\nprivate: true\n---\nJump box login for the portal\nnotes for me only\n", named: "Private")
        defer { desk.close() }
        let tap = AskTap(reply: "ANSWER\nnot sent")
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        let window = desk.controller.window
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: NSSize(width: 1180, height: 760)), display: true)
        _ = try desk.overlayView()
        desk.pump(0.3)
        desk.controller.askAI()
        desk.controller.prompt.field.string = "what is the login?"
        desk.controller.prompt.words = "what is the login?"
        desk.controller.prompt.send()
        for _ in 0..<4000 where desk.controller.prompt.isWorking { try? await Task.sleep(for: .milliseconds(20)) }
        try picture(window, "navy-1180x760-7-private")
        #expect(tap.sent.isEmpty)
    }
}
