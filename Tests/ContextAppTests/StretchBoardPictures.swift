import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Board 26: a paragraph pulled to its key points. See `BoardPictures.swift`.
@MainActor
@Suite(.serialized) struct StretchBoardPictures {
    private nonisolated static let sentences = [
        "Priya wants a first look at findings by January 15 and the full report a week later.",
        "She asked twice, so the date matters more to her than how finished it looks.",
        "Testing stays after 8 PM because the call center is live until then, and nobody there wants a repeat of what happened in March.",
        "Tom will be on the phone while we work and can stop us at any moment.",
        "Payroll is off the table, and so is everything that sends mail to customers.",
    ]
    private nonisolated static let long = (0..<20).map { sentences[$0 % sentences.count] }.joined(separator: " ")
    private nonisolated static let short = "Priya wants a first look at findings by January 15 and the full report a week later. Testing stays after 8 PM because the call center is live. Payroll is off the table."

    private func onTheBoard(size: Double = 18, theme: ColorTheme = .navy, _ body: () async throws -> Void) async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (size, theme)
        ContextTheme.themeChanged()
        try await body()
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
        try await onTheBoard {
            let d = try desk(plain)
            defer { d.close() }
            d.ext.hover(at: try d.edge())
            try boardPicture(d.desk.controller.window, 126)
            try await d.open()
            d.desk.pump(0.3)
            try boardPicture(d.desk.controller.window, 127)
            d.ext.step(-1)
            d.ext.step(-1)
            d.desk.pump(0.3)
            try boardPicture(d.desk.controller.window, 128)
            d.transport.delay = { _ in 60_000 }
            d.ext.canvas.slider.choose(9)
            d.desk.pump(0.3)
            try boardPicture(d.desk.controller.window, 129)
        }
        try await onTheBoard(size: 22) {
            let d = try desk("Call with Priya\n\(Self.long)\nwho owns the jump box? ask Tom\n")
            defer { d.close() }
            try await d.open(Self.long)
            d.ext.step(-1)
            d.desk.pump(0.3)
            try boardPicture(d.desk.controller.window, 130)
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
