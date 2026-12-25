import AppKit
import ContextAI
import ContextDomain
@testable import ContextApp
@testable import ContextMeter
import Foundation
import SwiftUI
import Testing

/// Renders the settings panel's General and Models tabs to PNGs in light
/// and dark, offscreen. Opt-in: set CONTEXT_SNAPSHOT_DIR (as the overlay
/// snapshots do); skipped otherwise. Uses a fake save closure and fake
/// API-key storage, so nothing touches the real settings file or Keychain.
@MainActor
@Suite(.serialized) struct SettingsPanelSnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pump(0.4)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func makeWindow(tab: SettingTab) -> (NSWindow, SettingsPanelModel) {
        var settings = ContextSettings()
        settings.fontSize = 18
        settings.clipboardHistory = true
        let model = SettingsPanelModel(
            settings: settings,
            save: { _ in },
            relayers: SettingsPanelModel.Relayers(
                dockChanged: {},
                menuBarChanged: {},
                pinChanged: { _ in },
                lookChanged: {},
                clipboardChanged: {},
                vaultChanged: { _ in }
            )
        )
        model.selectedTab = tab
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 640, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        window.contentView = NSHostingView(rootView: SettingsPanelView(
            model: model,
            aiLoadKey: { nil },
            aiStoreKey: { _ in }
        ))
        return (window, model)
    }

    @Test(.enabled(if: dir != nil)) func generalAndModelsLightAndDark() throws {
        for (tab, tabName) in [(SettingTab.general, "general"), (SettingTab.models, "models")] {
            let (window, _) = makeWindow(tab: tab)
            defer { window.orderOut(nil) }
            window.makeKeyAndOrderFront(nil)

            window.appearance = NSAppearance(named: .aqua)
            try snap(window, "settings-\(tabName)-light")

            window.appearance = NSAppearance(named: .darkAqua)
            try snap(window, "settings-\(tabName)-dark")
        }
    }

    // MARK: - Usage tab pictures (card M3)

    enum UsageKind { case full, empty, atLimit, unknown }

    func usageRow(_ id: Int64, day: String, job: ModelJob, tokens: Int, cost: Int? = 2_000_000,
                  cachedShare: Double = 0, estimated: Bool = false, outcome: String? = nil,
                  at: String = "2026-12-24T15:41:00.000Z") -> UsageRow {
        let input = tokens * 4 / 5
        return UsageRow(
            id: id, callID: UUID(), at: at, day: day, job: job, jobRaw: job.rawValue,
            background: job.isBackground, model: "made-up-model", noteID: nil,
            tokensIn: input, tokensCached: Int(Double(input) * cachedShare),
            tokensOut: tokens - input, tokensThinking: 0,
            costMicros: cost, estimated: estimated, outcome: outcome
        )
    }

    func usageSummary(kind: UsageKind) -> UsageMonthSummary {
        let days = UsageMonthSummary.dayStrings(fromDay: "2026-12-01", throughDay: "2026-12-24")
        guard kind != .empty else { return UsageMonthSummary.make(rows: [], days: days) }
        let dayTokens = [128_000, 141_000, 96_000, 152_000, 71_000, 31_000, 168_000, 178_000,
                         147_000, 133_000, 116_000, 63_000, 24_000, 174_000, 201_000, 227_000,
                         171_000, 252_000, 88_000, 51_000, 190_000, 214_000, 262_000, 90_000]
        let jobs: [ModelJob] = [.livingNote, .fillIn, .suggest, .embed, .ask, .livingNote]
        var rows: [UsageRow] = []
        for (index, day) in days.enumerated() {
            rows.append(usageRow(
                Int64(index + 1), day: day, job: jobs[index % jobs.count],
                tokens: dayTokens[index], cachedShare: index % 3 == 0 ? 0.71 : 0.1,
                estimated: index == 5
            ))
        }
        rows.append(usageRow(25, day: "2026-12-24", job: .suggest, tokens: 4_100, outcome: "taken", at: "2026-12-24T20:41:00.000Z"))
        rows.append(usageRow(26, day: "2026-12-24", job: .suggest, tokens: 4_000, outcome: "passed", at: "2026-12-24T20:40:00.000Z"))
        rows.append(usageRow(27, day: "2026-12-24", job: .ask, tokens: 6_200, at: "2026-12-24T19:58:00.000Z"))
        return UsageMonthSummary.make(rows: rows, days: days)
    }

    func makeUsageWindow(kind: UsageKind) -> NSWindow {
        var settings = ContextSettings()
        if kind == .atLimit { settings.usage.dailyLimit = 100_000 }
        let model = SettingsPanelModel(
            settings: settings,
            save: { _ in },
            relayers: SettingsPanelModel.Relayers(
                dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in },
                lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in },
                usageChanged: {}
            )
        )
        model.selectedTab = .usage
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-usage-snapshots-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let recorder = UsageRecorder(path: directory.appendingPathComponent("usage.sqlite").path)
        let meter = Meter(recorder: recorder, rules: settings.usage, confirm: { _ in false })
        let usageModel = UsageTabModel(panel: model, meter: meter)
        let summary = usageSummary(kind: kind)
        switch kind {
        case .unknown:
            usageModel.state = .unknown
        case .empty:
            usageModel.summary = summary
            usageModel.state = .loaded
            usageModel.todayAccounted = 0
        case .full, .atLimit:
            usageModel.summary = summary
            usageModel.state = .loaded
            usageModel.todayAccounted = summary.days.last?.tokens
        }
        usageModel.updateAttention()
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 700, height: 940),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        window.contentView = NSHostingView(rootView: SettingsPanelView(
            model: model,
            aiLoadKey: { nil },
            aiStoreKey: { _ in },
            makeUsageModel: { _ in usageModel }
        ))
        return window
    }

    @Test(.enabled(if: dir != nil)) func usageStatesLightAndDark() throws {
        for (kind, name) in [(UsageKind.full, "full"), (UsageKind.empty, "empty"),
                             (UsageKind.atLimit, "atlimit"), (UsageKind.unknown, "unknown")] {
            let window = makeUsageWindow(kind: kind)
            defer { window.orderOut(nil) }
            window.makeKeyAndOrderFront(nil)
            pump(0.8)

            window.appearance = NSAppearance(named: .aqua)
            try snap(window, "usage-\(name)-light")

            window.appearance = NSAppearance(named: .darkAqua)
            try snap(window, "usage-\(name)-dark")
        }
        UsageAttention.shared.isAtLimit = false
    }
}
