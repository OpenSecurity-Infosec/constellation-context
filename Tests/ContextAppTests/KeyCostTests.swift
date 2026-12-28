import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// What a key costs in a long note: with nothing in it but words, with tables,
/// and on a page of the writing look. Prints the times, for comparing one
/// version with another on the same Mac.
@MainActor
@Suite(.serialized) struct KeyCostTests {
    enum Page: String, CaseIterable, Sendable { case words, tables, inATable, report }

    static func note(_ page: Page, lines count: Int) -> String {
        var lines = ["# Title"]
        if page == .report { lines.append("#report") }
        for n in 0..<count {
            switch (page, n % 60) {
            case (.tables, 20), (.inATable, 20): lines += ["", "| Finding | Severity | Evidence |"]
            case (.tables, 21), (.inATable, 21): lines.append("| --- | --- | --- |")
            case (.tables, 22...30), (.inATable, 22...30): lines.append("| Row \(n) of the table | High | No **TTL** on the token |")
            case (.tables, 31), (.inATable, 31): lines.append("")
            default: lines.append(n % 3 == 0 ? "\(n) a line with **bold** words " + String(repeating: "and more of them ", count: 6) : "\(n) a line with **bold** words")
            }
        }
        return lines.joined(separator: "\n")
    }

    @Test(arguments: Page.allCases) func aKeyInALongNote(page: Page) throws {
        let desk = try Desk(Self.note(page, lines: 12_000))
        defer { desk.close() }
        desk.controller.window.setContentSize(NSSize(width: 1180, height: 760))
        let tv = try desk.overlayView(), text = tv.string as NSString
        let words = page == .inATable ? "Row 6024 of" : "\n6001 a line with"
        tv.setSelectedRange(NSRange(location: NSMaxRange(text.range(of: words)), length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.5)
        var took: [Double] = []
        for letter in String(repeating: "some words ", count: 8) {
            let started = ContinuousClock.now
            desk.type(String(letter), into: tv)
            tv.layoutSubtreeIfNeeded()
            took.append(Double((ContinuousClock.now - started).components.attoseconds) / 1e15)
            desk.pump(0.01)
        }
        took.sort()
        print("KEYCOST \(page.rawValue): median \(String(format: "%.2f", took[took.count / 2])) ms, 90 % \(String(format: "%.2f", took[took.count * 9 / 10])) ms")
        #expect(tv.string.contains("some words some words"))
    }
}
