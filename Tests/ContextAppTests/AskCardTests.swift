import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
import ContextVault
import Foundation
import InkCore
import SwiftUI
import Testing

/// The card of a circle-and-ask. In the real Library, on made-up boards.
@MainActor
@Suite(.serialized) struct AskCardTests {
    private let help = AskCircleTests()

    /// Outside the loop the picture has the page's color as the board shows it,
    /// whatever appearance the app has while it is made.
    @Test(arguments: [(NSAppearance.Name.aqua, NSAppearance.Name.darkAqua), (.darkAqua, .aqua)])
    func roundTheLoopThePictureHasTheColorOfTheBoardsOwnAppearance(_ look: NSAppearance.Name, _ around: NSAppearance.Name) async throws {
        let saved = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = .paper
        ContextTheme.themeChanged()
        let desk = try help.desk()
        defer { desk.end() }
        desk.window.appearance = NSAppearance(named: look)
        let view = try await desk.openBoard(AskCircleTests.path)
        try await desk.until("the look") { view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == look }
        let triangle = try #require(Lasso(points: [LassoPoint(x: 300, y: 100), LassoPoint(x: 900, y: 100), LassoPoint(x: 300, y: 300)]))
        var made: AskRegion?
        try #require(NSAppearance(named: around)).performAsCurrentDrawingAppearance {
            made = MainActor.assumeIsolated { AskRegion.make(lasso: triangle, in: view) }
        }
        let picture = try #require(made?.picture), rep = try help.pixels(picture.data)
        let corner = try help.color(rep, x: rep.pixelsWide - 3, y: rep.pixelsHigh - 3)
        let page = ContextTheme.resolved(.deep, in: .paper, dark: look == .darkAqua)
        #expect(abs(corner.red - page.redComponent) < 0.01 && abs(corner.green - page.greenComponent) < 0.01 && abs(corner.blue - page.blueComponent) < 0.01, "\(corner) \(page)")
    }
}
