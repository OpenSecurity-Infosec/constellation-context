import AppKit
import ContextAI
import ContextDomain
@testable import ContextApp
@testable import ContextMeter
import Foundation
import SwiftUI
import Testing

/// Board 36 (the Usage tab): a picture of the tab on made-up numbers in a
/// 1180 by 760 window, plus checks on what it shows. Temp stores only.
@MainActor
@Suite(.serialized) struct UsageBoardTests {
    /// The board's bar heights over 170 points at a 300k scale.
    static let barHeights: [Double] = [
        35.1, 40.2, 24.9, 49.9, 17, 6.8, 53.8, 58.4, 47.6, 43.6, 34.6, 10.2,
        5.1, 52.1, 66.9, 74.2, 55, 80.5, 22.7, 11.9, 61.8, 71.4, 111.1, 48.7,
    ]
    /// Month totals by job: tokens and price in millionths of a dollar.
    static let jobs: [(ModelJob, Int, Int)] = [
        (.livingNote, 640_000, 4_100_000), (.fillIn, 410_000, 5_300_000), (.suggest, 372_000, 1_200_000),
        (.embed, 260_000, 10_000), (.ask, 170_000, 2_400_000), (.summarize, 60_000, 400_000),
    ]

    static func localDate(hour: Int, minute: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: hour, minute: minute)) ?? Date()
    }

    /// A month of rows: each day split across the jobs, today's last
    /// calls kept apart so "Just now" has them.
    static func seed(_ harness: UsageTabTests.Harness, unpricedJob: ModelJob? = nil) throws {
        let store = try UsageStore(path: harness.usagePath)
        defer { store.close() }
        let total = jobs.map(\.1).reduce(0, +)
        let dayTokens = barHeights.map { Int($0 * 1_764.7) }
        func add(_ day: String, _ job: ModelJob, _ tokens: Int, _ at: Date, outcome: String? = nil) throws {
            guard tokens > 0 else { return }
            let entry = jobs.first { $0.0 == job }!
            let cost = job == unpricedJob ? nil : Int((Double(entry.2) * Double(tokens) / Double(entry.1)).rounded(.up))
            _ = try store.appendRaw(
                callID: UUID(), at: at, day: day, jobRaw: job.rawValue, background: job.isBackground,
                model: "m1", noteID: nil,
                use: TokenUse(input: tokens * 7 / 10, cached: tokens * 7 / 10 * 71 / 100, output: tokens - tokens * 7 / 10, costMicros: cost),
                outcomeRaw: outcome
            )
        }
        var spent = [ModelJob: Int]()
        for (index, tokens) in dayTokens.enumerated() where index < dayTokens.count - 1 {
            let day = String(format: "2026-12-%02d", index + 1)
            let at = UsageTabTests.Harness.date(day: day)
            for (job, jobTotal, _) in jobs {
                let part = tokens * jobTotal / total
                spent[job, default: 0] += part
                try add(day, job, part, at)
            }
        }
        // Today gets what is left of each job, less the four calls shown.
        let recents: [(ModelJob, Int, Date, String?)] = [
            (.suggest, 4_100, localDate(hour: 15, minute: 41), "taken"),
            (.suggest, 4_000, localDate(hour: 15, minute: 40), "passed"),
            (.livingNote, 1_300, localDate(hour: 15, minute: 30), nil),
            (.ask, 6_200, localDate(hour: 14, minute: 58), nil),
        ]
        for (job, jobTotal, _) in jobs {
            let used = recents.filter { $0.0 == job }.map(\.1).reduce(0, +)
            try add("2026-12-24", job, max(0, jobTotal - spent[job, default: 0] - used), localDate(hour: 9, minute: 0))
        }
        for (job, tokens, at, outcome) in recents.reversed() { try add("2026-12-24", job, tokens, at, outcome: outcome) }
    }

    func host(_ harness: UsageTabTests.Harness, model given: UsageTabModel? = nil) -> NSWindow {
        let model = given ?? harness.usageModel()
        let usage = UsageTabView(panel: harness.panelModel, makeModel: { _ in model })
        let tabs = ["General", "Writing", "Models", "Knowledge", "Refresh", "Usage", "AIs"]
        var chosen = "Usage"
        let page = ZStack(alignment: .topLeading) {
            Color.ctx(.window)
            VStack(spacing: 0) {
                HStack {
                    CtxSegmented(options: tabs, title: { $0 }, selection: Binding(get: { chosen }, set: { chosen = $0 }), style: .tabs)
                        .padding(.leading, 308)
                    Spacer()
                }
                .frame(height: 48)
                usage
            }
        }
        .ctxWindowBorder()
        .ignoresSafeArea()
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: boardWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: page)
        return window
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board36() async throws {
        let (savedTheme, savedSize) = (ContextSettings.shared.colorTheme, ContextSettings.shared.fontSize)
        defer { ContextSettings.shared.colorTheme = savedTheme; ContextSettings.shared.fontSize = savedSize; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = .navy
        ContextSettings.shared.fontSize = 18
        ContextTheme.themeChanged()

        let harness = UsageTabTests.Harness(initial: {
            var s = ContextSettings(); s.usage.dailyLimit = 250_000; s.usage.askOver = 100_000; return s
        }())
        try Self.seed(harness)
        let model = harness.usageModel()
        await model.load()
        #expect(model.state == .loaded)
        let window = host(harness, model: model)
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(1.5))
        let url = try boardPicture(window, 36)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: - What the tab shows

    @Test func sizesAreReadHowAPersonTypesThem() {
        #expect(UsageFormatting.tokens(from: "100k") == 100_000)
        #expect(UsageFormatting.tokens(from: " 1.5M ") == 1_500_000)
        #expect(UsageFormatting.tokens(from: "42,000") == 42_000)
        #expect(UsageFormatting.tokens(from: "0") == 0)
        #expect(UsageFormatting.tokens(from: "lots") == nil)
        #expect(UsageFormatting.tokens(from: "-5k") == nil)
        #expect(UsageFormatting.tokens(from: "") == nil)
        #expect(UsageFormatting.tokens(from: "99999999999999999999m") == nil)
    }

    @Test func aPriceShowsOnlyWhereOneIsKnown() {
        #expect(UsageFormatting.jobCost(micros: nil) == "no price")
        #expect(UsageFormatting.jobCost(micros: 4_100_000) == "$4.10")
        #expect(UsageFormatting.jobCost(micros: 4_000) == "<$0.01")
        #expect(UsageFormatting.jobCost(micros: 0) == "$0.00")
        #expect(UsageFormatting.callSize(4_000) == "4.0k")
        #expect(UsageFormatting.callSize(86_000) == "86k")
        #expect(UsageFormatting.callSize(999) == "999")
    }

    /// An unpriced job reads "no price" and the month's total says some
    /// prices are unknown, never a made-up sum; the tab also draws in a
    /// small window in paper light.
    @Test func anUnpricedJobAndASmallPaperWindow() async throws {
        let (savedTheme, savedSize) = (ContextSettings.shared.colorTheme, ContextSettings.shared.fontSize)
        defer { ContextSettings.shared.colorTheme = savedTheme; ContextSettings.shared.fontSize = savedSize; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = .paper
        ContextTheme.themeChanged()
        let harness = UsageTabTests.Harness()
        try Self.seed(harness, unpricedJob: .ask)
        let model = harness.usageModel()
        await model.load()
        #expect(model.summary?.costMicros == nil)
        #expect(model.summary?.jobs.first { $0.jobRaw == "ask" }?.costMicros == nil)
        #expect(model.summary?.jobs.first { $0.jobRaw == "suggest" }?.costMicros != nil)
        let window = host(harness, model: model)
        defer { window.orderOut(nil) }
        var frame = window.frame
        frame.size = NSSize(width: 760, height: 520)
        window.setFrame(frame, display: true)
        window.appearance = NSAppearance(named: .aqua)
        window.orderFront(nil)
        try await Task.sleep(for: .seconds(1))
        let view = try #require(window.contentView)
        #expect(view.bounds.width > 0)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
    }

    /// The choices at the limit, the ask-before line and Pause all change
    /// the settings through the panel, one setter each.
    @Test func choicesGoThroughThePanel() async throws {
        let harness = UsageTabTests.Harness()
        let model = harness.usageModel()
        await model.load()
        model.setAtLimit(.pauseAll)
        #expect(harness.panelModel.settings.usage.atLimit == .pauseAll)
        model.setAskOver(0)
        #expect(harness.panelModel.settings.usage.askOver == 0)
        model.setPaused(true)
        #expect(harness.panelModel.settings.usage.paused)
        #expect(harness.meter.isPaused)
    }
}
