import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Board 2: a call's rough lines, with the gaps filled. See `BoardPictures.swift`.
@MainActor
extension FillInTests {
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

    private func filled(_ text: String = fillInNote, size: NSSize = boardWindowSize, isDark: Bool = true, _ use: (FillDesk) throws -> Void) async throws {
        let d = try await FillDesk(text, size: size)
        defer { d.close() }
        d.desk.controller.window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        d.desk.controller.chrome.pointer(nil, height: size.height)
        d.view.setSelectedRange(NSRange(location: 0, length: 0))
        try await d.fill()
        #expect(d.added.count == 4)
        d.desk.pump(0.4)
        try use(d)
    }

    private func point(_ d: FillDesk, at words: String) throws {
        let chip = try #require(d.view.held?.elements.compactMap { $0 as? HeldChip }.first { $0.mark.new.contains(words) }), start = try #require(chip.filled?.start)
        d.view.held?.point(at: NSPoint(x: chip.frame.minX + start.x + 20, y: chip.frame.minY + 12))
        d.desk.pump(0.1)
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board02() async throws {
        try await onTheBoard {
            try await filled { d in
                try point(d, at: "call center")
                #expect(d.view.held?.card?.sources.first?.title == "Tom, 14 minutes in")
                try boardPicture(d.desk.controller.window, 2)
            }
        }
    }

    /// Not a board: the same elsewhere, to look at. Numbered from 102.
    @Test(.enabled(if: boardPicturesEnabled)) func otherSightsOfAFilledInNote() async throws {
        guard let folder = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] else { return }
        func take(_ d: FillDesk, _ number: Int) throws {
            d.desk.pump(0.3)
            let png = try windowPicture(d.desk.controller.window).representation(using: .png, properties: [:])
            try png?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("fill-\(number).png"))
        }
        for (theme, isDark, number) in [(ColorTheme.paper, false, 102), (.forest, false, 103), (.mocha, true, 104)] {
            try await onTheBoard(theme: theme) {
                try await filled(isDark: isDark) { d in
                    try point(d, at: "Tom does")
                    try take(d, number)
                }
            }
        }
        let list = fillInNote.replacingOccurrences(of: "\nstart", with: "\n- start").replacingOccurrences(of: "\nweb", with: "\n- web").replacingOccurrences(of: "\ntests", with: "\n  - tests").replacingOccurrences(of: "\nwho", with: "\n- [ ] who")
        try await onTheBoard(size: 22) {
            try await filled(list) { d in
                d.view.held?.elements.compactMap { $0 as? HeldChip }.first?.pressed?()
                try take(d, 105)
            }
            // The smallest window: lines wrap, and there is no margin.
            try await filled(list, size: NSSize(width: 420, height: 560)) { d in
                try take(d, 106)
                try point(d, at: "call center")
                try take(d, 107)
            }
        }
    }
}
