import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// What a pad with very many notes costs the main thread. Prints a table and
/// checks nothing, so it only runs when asked:
/// `CONTEXT_BENCH=1 ./Scripts/test.sh -c release -Xswiftc -enable-testing -Xswiftc -DDEBUG --filter BigVaultCost`
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CONTEXT_BENCH"] != nil)) struct BigVaultCostTests {
    /// Processor time of this thread and time on the clock, in milliseconds.
    private func cost(_ work: () throws -> Void) rethrows -> (cpu: Double, wall: Double) {
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        try work()
        return (Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - wall) / 1e6)
    }

    private func report(_ name: String, _ count: Int, _ runs: [(cpu: Double, wall: Double)]) {
        let cpu = runs.map(\.cpu).sorted(), wall = runs.map(\.wall).sorted()
        print(String(format: "BENCH %6d  %@ cpu median %.2f  wall median %.2f  longest %.2f", count, name.padding(toLength: 34, withPad: " ", startingAt: 0), cpu[cpu.count / 2], wall[wall.count / 2], wall.last ?? 0))
    }

    @Test(arguments: [100, 10_000]) func aPadOf(count: Int) throws {
        let vault = BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-big-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: vault.root) }
        try vault.ensure()
        let words = String(repeating: "alpha bravo charlie delta echo foxtrot\n", count: 25)
        for n in 0..<count { try Data("Note \(n)\n\(words)".utf8).write(to: vault.scratch.appendingPathComponent("Note \(n).md")) }
        _ = Workspace(vault: vault).store(for: .scratch)

        var launch: [(Double, Double)] = [], shown: [(Double, Double)] = []
        for _ in 0..<5 {
            var controller: ContextWindowController!
            launch.append(cost { controller = ContextWindowController(workspace: Workspace(vault: vault), live: false) })
            shown.append(cost {
                controller.show()
                if let tv = find(controller.window) { type("x", tv) }
            })
            #expect(controller.openText.contains("x"))
            controller.flushNow()
            controller.window.orderOut(nil)
        }
        report("launch", count, launch)
        report("first show to first letter", count, shown)

        let controller = ContextWindowController(workspace: Workspace(vault: vault), live: false)
        controller.show()
        let tv = try #require(find(controller.window)), store = controller.store, open = controller.openNotes
        defer { controller.window.orderOut(nil) }
        func spin() { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        func each(_ name: String, _ times: Int = 9, before: () throws -> Void = {}, _ work: () throws -> Void) throws {
            var runs: [(Double, Double)] = []
            for _ in 0..<times { try before(); spin(); runs.append(try cost(work)) }
            report(name, count, runs)
        }
        try each("a key") { type("x", tv) }
        try each("save after a key", before: { type("y", tv) }) { controller.flushNow() }
        try each("show again to a letter", before: { controller.window.orderOut(nil) }) { controller.show(); type("z", tv) }
        let url = try #require(store.fileURL(id: controller.noteID))
        var n = 0
        try each("the open note changed outside", before: {
            controller.flushNow()
            n += 1
            try Data("changed \(n)\n\(words)".utf8).write(to: url, options: .atomic)
        }) { open.noteFilesChanged(paths: []) }
        #expect(controller.openText.hasPrefix("changed"))
        try each("next note") { controller.nextNote() }
        try each("new note", 5, before: { type("n", tv) }) { controller.newNote() }
        try each("move to The Void", 5) { controller.trashCurrent() }
        try each("whole folder read again", 5) { store.reloadFromDisk() }
        spin()
    }

    private func type(_ text: String, _ tv: ContextTextView) { tv.insertText(text, replacementRange: tv.selectedRange()) }

    private func find(_ window: NSWindow) -> ContextTextView? {
        func look(_ view: NSView) -> ContextTextView? { (view as? ContextTextView) ?? view.subviews.lazy.compactMap(look).first }
        window.contentView?.layoutSubtreeIfNeeded()
        return window.contentView.flatMap(look)
    }
}
