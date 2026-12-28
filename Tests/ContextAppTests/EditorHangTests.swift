import AppKit
@testable import ContextApp
import Foundation
import Testing

/// The page asks TextKit to lay lines out again whenever marks come or go.
/// Asked in the wrong way, TextKit kept a paragraph that has no place in the
/// text any more. That left a hole in the page, and looking for a place below
/// the hole never ended: the app hung and its memory grew to many gigabytes.
@MainActor @Suite(.serialized) struct EditorHangTests {
    enum Step: Sendable, CustomTestStringConvertible {
        case insert(String), delete, caret(Int), draw
        var testDescription: String { "\(self)" }
    }

    static let page = "# Larkspur findings\nplain words here\nsome **bold** words here\n## A heading here\n\n| Finding | Severity |\n| --- | --- |\n| Password reset | High |\n| VPN portal | Low |\n\nTom has the rest.\n"

    func open(width: CGFloat) throws -> (Desk, ContextTextView) {
        let desk = try Desk(Self.page)
        desk.controller.window.setContentSize(NSSize(width: width, height: 760))
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: (Self.page as NSString).length, length: 0))
        desk.pump(0.02)
        return (desk, tv)
    }

    func take(_ step: Step, _ tv: ContextTextView, _ desk: Desk) {
        switch step {
        case .insert(let words): tv.insertText(words, replacementRange: tv.selectedRange())
        case .delete: tv.deleteBackward(nil)
        case .caret(let place): tv.setSelectedRange(NSRange(location: min(place, (tv.string as NSString).length), length: 0))
        case .draw: desk.pump(0.01); EditorQuietMarksTests().lay(tv)
        }
    }

    /// Every line begins where the one above ends, and is as high as when the
    /// whole page is laid out anew.
    func checkPage(_ tv: ContextTextView, _ note: String) throws {
        let marks = EditorQuietMarksTests(), layout = try #require(tv.textLayoutManager)
        let now = marks.frames(tv)
        for (above, line) in zip(now, now.dropFirst()) where abs(above.maxY - line.minY) > 0.01 {
            Issue.record("a hole from \(above.maxY) to \(line.minY): \(note)")
            return
        }
        layout.invalidateLayout(for: layout.documentRange)
        #expect(marks.frames(tv) == now, "\(note)")
    }

    /// The shortest ways there were to it. Nothing is drawn between the steps,
    /// as when keys come faster than the screen.
    @Test(arguments: [
        (300, [.insert("`"), .caret(61), .caret(87), .delete]),
        (300, [.insert("\\|"), .caret(5), .caret(109), .delete]),
        (300, [.insert("> | a |\n|-|"), .caret(52), .caret(121), .delete]),
        (480, [.insert("||||\n"), .caret(89), .caret(34), .delete]),
        (1180, [.insert("---\n"), .caret(0), .caret(120), .delete]),
        (1180, [.insert("|\n|-|\n|\n"), .caret(11), .caret(172), .delete]),
    ] as [(CGFloat, [Step])]) func fastKeysLeaveNoHole(width: CGFloat, steps: [Step]) throws {
        let (desk, tv) = try open(width: width)
        defer { desk.close() }
        HangGuard.one.begin("\(steps)")
        defer { HangGuard.one.end() }
        for step in steps { take(step, tv, desk) }
        tv.layoutSubtreeIfNeeded()
        desk.pump(0.02)
        try checkPage(tv, "\(steps)")
    }

    /// Edits at far places, drawn only after every tenth. Most of these hung.
    @Test(arguments: [18, 19, 28, 43, 54]) func manyFastEditsAtFarPlacesEnd(seed: UInt64) throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func random(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(1, limit)))
        }
        let pieces = ["|", " | ", "\\|", "`", "\n", "|---|---|\n", "| a | b |\n", "||||\n", "|\n|-|\n|\n", "| c | d |\n", "---\n", "```\n", "> | a |\n|-|", "#report ", "| |", "ab"]
        let (desk, tv) = try open(width: [300, 480, 1180][Int(seed % 3)])
        defer { desk.close(); HangGuard.one.end() }
        for count in 0..<150 {
            let step: Step
            switch random(6) {
            case 0, 1, 2: step = .insert(pieces[random(pieces.count)])
            case 3: step = .delete
            default: step = .caret(random((tv.string as NSString).length + 1))
            }
            HangGuard.one.begin("seed \(seed), step \(count): \(step)")
            take(step, tv, desk)
            if count % 10 == 0 { take(.draw, tv, desk) }
        }
        try checkPage(tv, "seed \(seed)")
    }
}

/// Ends the test process when a step takes too long or too much memory, after
/// it has written down where. A page that hangs would take the machine down.
private final class HangGuard: @unchecked Sendable {
    static let one = HangGuard()
    private let lock = NSLock()
    private var started: Date?, note = "", isOn = false

    func begin(_ note: String) {
        lock.lock()
        started = Date()
        self.note = note
        let was = isOn
        isOn = true
        lock.unlock()
        if !was { Thread.detachNewThread { self.watch() } }
    }

    func end() { lock.lock(); started = nil; lock.unlock() }

    private func watch() {
        while true {
            Thread.sleep(forTimeInterval: 0.25)
            lock.lock()
            let start = started, note = note
            lock.unlock()
            guard let start, Date().timeIntervalSince(start) > 20 || Self.gigabytes() > 6 else { continue }
            print("EditorHangTests: \(Self.gigabytes()) GB, \(Int(Date().timeIntervalSince(start))) s in \(note)")
            let sample = Process(), file = FileManager.default.temporaryDirectory.appendingPathComponent("hang-\(getpid()).txt")
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = ["\(getpid())", "1", "-file", file.path]
            try? sample.run()
            for _ in 0..<40 where sample.isRunning && Self.gigabytes() < 8 { Thread.sleep(forTimeInterval: 0.25) }
            let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            for line in lines.drop(while: { !$0.contains("EditorHangTests") }).prefix(80) { print(line) }
            try? FileManager.default.removeItem(at: file)
            fflush(stdout)
            _exit(9)
        }
    }

    private static func gigabytes() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_073_741_824
    }
}
