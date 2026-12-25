import AppKit
@testable import ContextApp
import Foundation
import Testing

/// Renders the AI history window — empty, list, one turn, a conflict —
/// to PNGs in light and dark, offscreen. Opt-in: set
/// CONTEXT_SNAPSHOT_DIR (as the overlay snapshots do); skipped
/// otherwise. Temp vault, made-up sample content only.
@MainActor
@Suite(.serialized) struct AIHistorySnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pump(0.5)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func makeWindow(_ bench: AIHistoryBench) -> AIHistoryWindowController {
        let controller = AIHistoryWindowController(workspace: bench.ws)
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 980, height: 720), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        return controller
    }

    func bothAppearances(_ window: NSWindow, _ scene: String) throws {
        window.appearance = NSAppearance(named: .aqua)
        try snap(window, "ai-history-\(scene)-light")
        window.appearance = NSAppearance(named: .darkAqua)
        try snap(window, "ai-history-\(scene)-dark")
    }

    @Test(.enabled(if: dir != nil)) func emptyLightAndDark() async throws {
        let bench = AIHistoryBench()
        defer { bench.cleanup() }
        let controller = makeWindow(bench)
        defer { controller.window.orderOut(nil) }
        await controller.model.refresh()
        try bothAppearances(controller.window, "empty")
    }

    @Test(.enabled(if: dir != nil)) func listWaitingAndKeptLightAndDark() async throws {
        let bench = AIHistoryBench()
        defer { bench.cleanup() }
        try bench.put("Sample alpha body.\n", at: "Scratch/Alpha.md")
        try bench.put("Sample bravo body.\n", at: "Scratch/Bravo.md")
        try bench.edit([("alpha", "ALPHA")], at: "Scratch/Alpha.md",
                       turn: "t-waiting", asked: "tidy the sample notes", did: "Tidied the sample notes")
        try bench.edit([("bravo", "BRAVO")], at: "Scratch/Bravo.md",
                       turn: "t-kept", saving: .rightAway, asked: "tidy the sample notes", did: "Tidied the sample notes")
        let controller = makeWindow(bench)
        defer { controller.window.orderOut(nil) }
        await controller.model.refresh()
        await controller.model.refresh()
        try bothAppearances(controller.window, "list")
    }

    @Test(.enabled(if: dir != nil)) func oneTurnLightAndDark() async throws {
        let bench = AIHistoryBench()
        defer { bench.cleanup() }
        try bench.put("The old harbour lights still work.\n", at: "Scratch/Harbour.md")
        try bench.put("A ferry leaves at dawn.\n", at: "Scratch/Ferry.md")
        try bench.edit([("old harbour lights", "new harbour lights")],
                       at: "Scratch/Harbour.md", turn: "t-one", asked: "sort out the sample harbour notes",
                       did: "Updated the harbour notes")
        try bench.edit([("dawn", "first light")],
                       at: "Scratch/Ferry.md", turn: "t-one", asked: "sort out the sample harbour notes",
                       did: "Updated the harbour notes")
        let controller = makeWindow(bench)
        defer { controller.window.orderOut(nil) }
        await controller.model.refresh()
        await controller.model.refresh()
        try bothAppearances(controller.window, "one-turn")
    }

    @Test(.enabled(if: dir != nil)) func conflictLightAndDark() async throws {
        let bench = AIHistoryBench()
        defer { bench.cleanup() }
        try bench.conflictNote()
        let controller = makeWindow(bench)
        defer { controller.window.orderOut(nil) }
        await controller.model.refresh()
        await controller.model.refresh()
        controller.model.keepAll()
        await controller.model.refresh()
        await controller.model.refresh()
        pump(0.3)
        try bothAppearances(controller.window, "conflict")
    }
}
