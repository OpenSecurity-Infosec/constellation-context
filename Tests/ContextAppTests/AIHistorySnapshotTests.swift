import AppKit
@testable import ContextApp
import Foundation
import Testing

private let aiHistorySnapshots = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) }

/// Draws the window to PNGs, light and dark, offscreen. Only with
/// CONTEXT_SNAPSHOT_DIR set. Temp vault, made-up notes.
@MainActor
@Suite(.serialized, .enabled(if: aiHistorySnapshots != nil)) struct AIHistorySnapshotTests {
    func snap(_ b: AIHistoryBench, _ name: String, press: (AIHistoryModel) -> Void = { _ in }) async throws {
        let dir = try #require(aiHistorySnapshots), ws = b.ws
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let controller = AIHistoryWindowController(model: AIHistoryModel(workspace: { ws }))
        defer { controller.window.close() }
        controller.window.makeKeyAndOrderFront(nil)
        await controller.model.refresh()
        press(controller.model)
        await ready(controller.model)
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            controller.window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .seconds(1))
            let view = try #require(controller.window.contentView?.superview)
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try #require(image.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("ai-history-\(name)-\(look).png"))
        }
    }

    func tagged(_ b: AIHistoryBench) throws {
        for name in ["Harbour kickoff", "Ferry times", "Remote access notes", "Pier lamps", "Rope sizes", "Router settings", "Gate versions"] {
            try b.put("Sample line about \(name)\n", at: "Scratch/\(name).md")
            try b.edit([("about", "about #harbour")], at: "Scratch/\(name).md", turn: "t-tags", saving: .rightAway,
                       asked: "sort out the harbour notes", did: "Tagged 7 notes and linked them")
        }
    }

    @Test func empty() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try await snap(b, "empty")
    }

    @Test func aTaggingTurn() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("The old harbour lights still work.\n", at: "Scratch/Lights.md")
        try b.edit([("old", "new")], at: "Scratch/Lights.md", turn: "t-lights")
        try tagged(b)
        try await snap(b, "tagged") { $0.select("t-tags") }
    }

    @Test func aMixedTurn() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("The old harbour lights still work.\nThe pier is closed.\n", at: "Scratch/Lights.md")
        try b.put("A ferry leaves at dawn.\n", at: "Scratch/Ferry.md")
        try b.edit([("old", "new")], at: "Scratch/Lights.md", saving: .rightAway, did: "Brought the harbour notes up to date")
        try b.edit([("is closed", "opens on Monday, " + String(repeating: "when the rails are dry, ", count: 12))], at: "Scratch/Lights.md")
        try b.edit([("leaves at", "leaves\nat")], at: "Scratch/Ferry.md")
        try await snap(b, "mixed")
    }

    @Test func aConflict() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.conflictNote()
        try await snap(b, "conflict") { $0.keepAll() }
    }

    @Test func aPrivateNote() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha #private\n", at: "Scratch/A.md")
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", saving: .rightAway, did: "Fixed a word")
        try b.hand("ALPHA", "ALPHA #private", at: "Scratch/A.md")
        try await snap(b, "private")
    }
}
