import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Board 26: a paragraph pulled to its key points. See `BoardPictures.swift`.
/// Part of the suite that also changes the text size, so that it runs one after
/// the other with it.
@MainActor
extension StretchTests {
    private nonisolated static let sentences = [
        "Priya wants a first look at findings by January 15 and the full report a week later.",
        "She asked twice, so the date matters more to her than how finished it looks.",
        "Testing stays after 8 PM because the call center is live until then, and nobody there wants a repeat of what happened in March.",
        "Tom will be on the phone while we work and can stop us at any moment.",
        "Payroll is off the table, and so is everything that sends mail to customers.",
    ]
    /// 310 words, as on the board.
    private nonisolated static let long = (0..<20).flatMap { sentences[$0 % sentences.count].split(separator: " ") }.prefix(309).joined(separator: " ") + " too."
    private nonisolated static let short = "Priya wants a first look at findings by January 15 and the full report a week later. Testing stays after 8 PM because the call center is live. Payroll is off the table."

    private func onTheBoard(size: Double = 18, theme: ColorTheme = .navy, _ body: @MainActor () async throws -> Void) async throws {
        let saved = ContextSettings.shared.colorTheme
        defer {
            ContextSettings.shared.colorTheme = saved
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.colorTheme = theme
        try await withStretchSize(size) {
            ContextTheme.themeChanged()
            try await body()
        }
    }

    private func desk(_ text: String, size: NSSize = boardWindowSize) throws -> StretchDesk {
        let d = try StretchDesk(text, size: size) { $0.reply = { _, _ in stretchAnswer("Priya wants first findings by January 15.", Self.short) } }
        d.desk.controller.window.appearance = NSAppearance(named: .darkAqua)
        d.desk.controller.chrome.pointer(nil, height: size.height)
        d.desk.pump(0.2)
        return d
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board26() async throws {
        try await onTheBoard {
            let d = try desk("Call with Priya\n\(Self.long)\n\nwho owns the jump box? ask Tom\n")
            defer { d.close() }
            try await d.open(Self.long)
            d.ext.step(-1)
            d.ext.canvas.slider.choose(2)
            await d.until("plainer") { !d.waiting }
            d.desk.pump(0.3)
            let url = try boardPicture(d.desk.controller.window, 26)
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(d.ext.shown == Self.short)
        }
    }

    /// Not a board: the same at other places, to look at. Numbered from 126.
    @Test(.enabled(if: boardPicturesEnabled)) func otherSights() async throws {
        let plain = "# Call with Priya\n\n\(stretchParagraph)\n\nwho owns the jump box? ask Tom\n"
        let real = "# Call with Priya\n\n\(Self.long)\n\nwho owns the jump box? ask Tom\n"
        // Numbers from 126 at size 18, and from 226 at 22.
        for (size, first) in [(18.0, 126), (22.0, 226)] {
            try await onTheBoard(size: size) {
                let d = try desk(plain)
                defer { d.close() }
                @MainActor func take(_ number: Int) throws {
                    d.desk.pump(0.3)
                    #expect(ContextSettings.shared.fontSize == CGFloat(size))
                    #expect((d.tv.textStorage?.attribute(.font, at: d.range("who").location, effectiveRange: nil) as? NSFont)?.pointSize == CGFloat(size))
                    try boardPicture(d.desk.controller.window, number)
                }
                d.ext.hover(at: try d.edge())
                try take(first)
                try await d.open()
                try take(first + 1)
                d.ext.step(-1)
                try take(first + 2)
                d.ext.step(-1)
                try take(first + 3)
                d.transport.delay = { _ in 60_000 }
                d.ext.canvas.slider.choose(9)
                try take(first + 4)
                d.key(53, "\u{1B}")
                d.transport.delay = { _ in 0 }
                try await d.open()
                d.ext.step(-1)
                d.ext.step(-1)
                d.ext.finish()
                d.tv.insertText(" Ada pays.", replacementRange: NSRange(location: NSMaxRange(d.range("by January 15.")), length: 0))
                d.tv.setSelectedRange(d.range("Ada"))
                #expect(d.ext.openAtCaret() == nil)
                d.ext.step(1)
                try take(first + 5)
            }
            // The board's own paragraph in a note as the app makes them, pulled
            // from its edge.
            try await onTheBoard(size: size) {
                let d = try desk(real)
                defer { d.close() }
                let clip = try #require(d.tv.enclosingScrollView?.contentView)
                clip.scroll(to: NSPoint(x: 0, y: max(0, try d.edge(of: Self.long).y - clip.bounds.height + 60)))
                try await d.open(Self.long)
                try d.pull(to: .keyPoints)
                d.desk.pump(0.3)
                #expect((d.tv.textStorage?.attribute(.font, at: d.range("who").location, effectiveRange: nil) as? NSFont)?.pointSize == CGFloat(size))
                try boardPicture(d.desk.controller.window, first + 6)
            }
        }
        try await onTheBoard {
            let d = try desk(plain, size: NSSize(width: 560, height: 640))
            defer { d.close() }
            try await d.open()
            d.ext.step(-1)
            d.desk.pump(0.3)
            try smallPicture(d.desk.controller.window, "narrow")
        }
    }

    private func smallPicture(_ window: NSWindow, _ name: String) throws {
        let path = try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"])
        let png = try #require(try windowPicture(window).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
    }
}
