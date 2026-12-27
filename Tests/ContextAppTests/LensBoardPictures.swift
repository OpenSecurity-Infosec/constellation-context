import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// Board 25: the lens for the client over a page of findings. See
/// `BoardPictures.swift`. The board's "Fix: about a day" stands nowhere on the
/// page, so no lens says it.
@MainActor
extension LensTests {
    private nonisolated static let page = """
    # Larkspur findings
    The gateway runs 9.1.4 build 2207, out of support since March, and prints that on /remote/login. A reset token has no TTL, so one stolen from a mailbox still works days later.
    | Finding | Severity | Evidence |
    | --- | --- | --- |
    | Password reset link never expires | High | No TTL on token |
    | VPN portal shows its version | High | Banner on /remote/login |
    | Admin page reachable from guest Wi-Fi | High | 443 open from VLAN 40 |
    | Session survives sign-out | Medium | JWT not revoked |

    Note to self: Tom was annoyed about the VPN one. Go easy.

    """
    private nonisolated static let plain = [
        "Password reset link never expires": "Old reset links still open accounts", "No TTL on token": "The link never runs out",
        "VPN portal shows its version": "Sign-in page tells attackers your version", "Banner on /remote/login": "Anyone can read it there",
        "Admin page reachable from guest Wi-Fi": "Guests can reach the admin page", "443 open from VLAN 40": "Door 443 is open from VLAN 40",
        "Session survives sign-out": "Signing out doesn’t fully sign you out", "JWT not revoked": "The old sign-in stays good",
        "Larkspur findings": "What we found at Larkspur",
    ]

    private func onTheBoard(theme: ColorTheme = .navy, _ body: @MainActor () async throws -> Void) async throws {
        let saved = ContextSettings.shared.colorTheme
        defer {
            ContextSettings.shared.colorTheme = saved
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.colorTheme = theme
        try await withStretchSize(18) {
            ContextTheme.themeChanged()
            try await body()
        }
    }

    private func desk(size: NSSize = boardWindowSize) throws -> LensDesk {
        let d = try LensDesk(Self.page, size: size) { d in
            d.transport.reply = { _, page in
                guard page.contains("\"id\"") else { return "" }
                return lensAnswer(page) { Self.plain[$0] ?? ($0.hasPrefix("The gateway") ? $0.replacingOccurrences(of: "9.1.4", with: "10") : $0) }
            }
        }
        d.desk.controller.window.appearance = NSAppearance(named: .darkAqua)
        d.desk.controller.chrome.pointer(nil, height: size.height)
        d.desk.pump(0.2)
        return d
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board25() async throws {
        try await onTheBoard {
            let d = try desk()
            defer { d.close() }
            await d.open()
            d.desk.pump(0.3)
            let url = try boardPicture(d.desk.controller.window, 25)
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(d.ext.spots().contains { if case .reading = $0.sight { true } else { false } })
        }
    }

    /// Not a board: the other lenses and places, to look at. Numbered from 325.
    @Test(.enabled(if: boardPicturesEnabled)) func otherLenses() async throws {
        try await onTheBoard {
            let d = try desk()
            defer { d.close() }
            await d.open()
            try await d.hold(over: "The gateway")
            try boardPicture(d.desk.controller.window, 325)
            try await d.hold(over: "Note to self")
            try boardPicture(d.desk.controller.window, 326)
            d.transport.reply = { _, page in
                page.contains("Session survives") ? #"{"items":[{"id":1,"words":"Password reset link never expires","why":"nothing on the page proves it"}]}"# : #"{"items":[]}"#
            }
            d.ext.choose(.risky)
            await d.settle()
            try boardPicture(d.desk.controller.window, 327)
        }
        let text = """
        # Kickoff with Priya

        Testing starts at 8 PM because the call center is live until then. [[Kickoff call]]
        Payroll is off the table.[^1]
        The report is due on January 22, a week after the first look. https://example.com/plan

        [^1]: Tom, on the phone

        """
        try await onTheBoard {
            let d = try LensDesk(text) { try $0.desk.keepAIEdit(find: "Testing starts at 8 PM", replace: "All testing starts at 9 PM"); $0.desk.controller.openNotes.checkFiles() }
            defer { d.close() }
            d.desk.controller.window.appearance = NSAppearance(named: .darkAqua)
            d.desk.controller.chrome.pointer(nil, height: boardWindowSize.height)
            await d.until("taken in") { d.tv.string.contains("9 PM") }
            await d.open(.changed)
            try await d.hold(over: "Payroll")
            try boardPicture(d.desk.controller.window, 328)
            d.ext.choose(.source)
            await d.settle()
            try boardPicture(d.desk.controller.window, 329)
        }
        for (theme, name) in [(ColorTheme.navy, "narrow"), (.paper, "light")] {
            try await onTheBoard(theme: theme) {
                let d = try desk(size: theme == .navy ? NSSize(width: 560, height: 640) : boardWindowSize)
                defer { d.close() }
                if theme != .navy { d.desk.controller.window.appearance = NSAppearance(named: .aqua) }
                await d.open()
                d.desk.pump(0.3)
                let path = try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"])
                let png = try #require(try windowPicture(d.desk.controller.window).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("lens-\(name).png"))
            }
        }
    }
}
