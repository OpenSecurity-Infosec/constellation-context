import AppKit
import ContextDomain
import ContextMeter
import SwiftUI

/// The Usage tab, drawn as its board: on the left this month's total,
/// one bar a day with a draggable daily-limit line, what happens at the
/// limit and the ask-before line; on the right tokens by job, the last
/// calls, Pause all and Export CSV. It brings its own two columns
/// (`CtxTwoColumnPage`) and fills the page under the tabs. Views only
/// present: every number comes from `UsageTabModel`, every change goes
/// through the settings panel model.
struct UsageTabView: View {
    let panel: SettingsPanelModel
    var makeModel: (@MainActor (SettingsPanelModel) -> UsageTabModel)?

    @State private var usageModel: UsageTabModel?
    @State private var askOverText = ""
    @State private var exportFailed = false
    @State private var draggingLimit = false
    /// The drag scale frozen when a limit drag starts; nil between
    /// drags. Recomputing it from the limit being dragged would
    /// move the scale under the pointer and run away.
    @State private var frozenDragScale: Int?
    @State private var dragStartY = 0.0
    @FocusState private var askFocused: Bool
    @FocusState private var chartFocused: Bool

    var body: some View {
        Group {
            if let usageModel {
                content(usageModel)
            } else {
                Text("Reading this month's usage…")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.secondary))
                    .padding(64)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task {
            if usageModel == nil {
                usageModel = makeModel?(panel) ?? UsageTabModel(panel: panel, meter: UsageMetering.meter)
            }
            syncAskText()
            if usageModel?.state == .loading {
                await usageModel?.load()
            }
        }
        .onChange(of: usageModel?.refresher.counter ?? 0) { _, _ in
            // A call settled, midnight passed, or the window showed
            // again (the refresher batches these to one a second).
            Task { await usageModel?.requestRefresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            usageModel?.refresher.bump()
        }
        .onAppear {
            usageModel?.refresher.bump()
        }
        .onChange(of: panel.settings.usage.dailyLimit) { _, _ in
            usageModel?.settingsChanged()
        }
        .onChange(of: panel.settings.usage.askOver) { _, value in
            if !askFocused { askOverText = UsageFormatting.compact(value) }
        }
        .onChange(of: askFocused) { _, focused in
            if !focused { commitAskOver() }
        }
    }

    private func syncAskText() {
        askOverText = UsageFormatting.compact(panel.settings.usage.askOver)
    }

    private func commitAskOver() {
        // Typing 0 means "Never ask". Otherwise the field being gone
        // (toggled off) or emptied just puts the saved value back.
        if let value = UsageFormatting.tokens(from: askOverText) {
            if value == 0 {
                panel.setAskOver(0)
            } else if panel.settings.usage.askOver > 0 {
                panel.setAskOver(value)
            }
        }
        askOverText = UsageFormatting.compact(panel.settings.usage.askOver)
    }

    // MARK: - Page

    /// Sizes read off the board, in points.
    private enum Board {
        static let leftWidth: CGFloat = 546
        static let rightWidth: CGFloat = 440
        static let chartHeight: CGFloat = 170
    }

    @ViewBuilder
    private func content(_ usage: UsageTabModel) -> some View {
        let showJobs = usage.state == .loaded && (usage.summary.map { !$0.isEmpty } ?? false)
        CtxTwoColumnPage {
            // The page gives the left column 530; the board draws it 546.
            leftColumn(usage)
                .padding(.trailing, -16)
        } right: {
            rightColumn(usage, showJobs: showJobs)
        }
    }

    // MARK: - Left column

    @ViewBuilder
    private func leftColumn(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "What Context itself used")
                .frame(height: 40, alignment: .leading)
                .padding(.top, 14)
            header(usage)
            controls(usage)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: Board.leftWidth, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func header(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch usage.state {
            case .loading:
                Text("Reading this month's usage…")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.ctx(.secondary))
                    .padding(.top, 18)
            case .unknown:
                Text("Context can't read its usage totals yet, so this month's total is unknown.")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.ctx(.secondary))
                    .padding(.top, 18)
            case .loaded:
                if let summary = usage.summary, !summary.isEmpty {
                    HStack(alignment: .center, spacing: 33) {
                        Text(UsageFormatting.compact(summary.totalTokens))
                            .font(.system(size: 44))
                            .foregroundStyle(Color.ctx(.text))
                        Text("tokens in \(monthName(summary)), \(UsageFormatting.costWords(micros: summary.costMicros))")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.ctx(.secondary))
                            .offset(y: -1)
                    }
                    .frame(height: 54, alignment: .leading)
                    .padding(.top, 20)
                    .accessibilityElement(children: .combine)
                    Text("Only its own work. What Servitor or Claude Code use is theirs.")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.ctx(.secondary))
                        .frame(height: 23, alignment: .leading)
                        .padding(.top, 2)
                    if let line = usage.estimatedLine {
                        Text(line)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.ctx(.secondary))
                            .padding(.top, 4)
                    }
                    if let line = usage.atLimitLine {
                        Text(line)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.ctx(.secondary))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                            .accessibilityIdentifier("settings.usage.atLimitLine")
                    }
                    highlighted("usage.dailyLimit") { chart(usage, summary) }
                        .padding(.top, 69)
                } else {
                    Text("Nothing used this month yet.")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.ctx(.secondary))
                        .padding(.top, 18)
                    if let line = usage.atLimitLine {
                        Text(line)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.ctx(.secondary))
                            .padding(.top, 4)
                            .accessibilityIdentifier("settings.usage.atLimitLine")
                    }
                }
            }
        }
    }

    // MARK: - Chart

    private static let chartHeight: CGFloat = Board.chartHeight

    @ViewBuilder
    private func chart(_ usage: UsageTabModel, _ summary: UsageMonthSummary) -> some View {
        let limit = usage.usage.dailyLimit
        // While dragging, the scale frozen at the drag's start
        // stands (with its headroom above the line); between drags
        // the chart scale with the same headroom, so the line sits
        // where the drag will pick it up.
        let maxValue = frozenDragScale
            ?? UsageFormatting.dragScale(dayTokens: summary.days.map(\.tokens), dailyLimit: limit)
        let monthDays = max(monthLength(summary), summary.days.count)
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<monthDays, id: \.self) { index in
                        if index < summary.days.count {
                            bar(summary.days[index], isToday: index == summary.days.count - 1, maxValue: maxValue)
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(height: Self.chartHeight, alignment: .bottom)
                if limit > 0 {
                    Rectangle()
                        .fill(Color.ctx(.live))
                        .frame(height: 1)
                        .frame(maxWidth: .infinity)
                        .offset(y: Self.chartHeight * (1 - Double(limit) / Double(maxValue)))
                }
                Rectangle()
                    .fill(Color.ctx(.faint))
                    .frame(height: 1)
                    .frame(maxWidth: .infinity)
                    .offset(y: Self.chartHeight)
                Text(limit > 0 ? "daily limit, \(UsageFormatting.compact(limit))" : "No limit, drag here to set one")
                    .font(.system(size: 13))
                    .foregroundStyle(limit > 0 ? Color.ctx(.live) : Color.ctx(.secondary))
                    .frame(height: 20)
                    .offset(y: 4)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("settings.usage.dailyLimitLabel")
            }
            .frame(height: Self.chartHeight, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(limitDrag(usage, summary: summary))
            .onTapGesture(count: 2) { usage.clearDailyLimit() }
            .onTapGesture { chartFocused = true }
            .focusable()
            .focused($chartFocused)
            .onKeyPress(.upArrow) { usage.adjustDailyLimit(bySteps: 1); return .handled }
            .onKeyPress(.rightArrow) { usage.adjustDailyLimit(bySteps: 1); return .handled }
            .onKeyPress(.downArrow) { usage.adjustDailyLimit(bySteps: -1); return .handled }
            .onKeyPress(.delete) { usage.clearDailyLimit(); return .handled }
            .onKeyPress(.deleteForward) { usage.clearDailyLimit(); return .handled }
            .onKeyPress(.leftArrow) { usage.adjustDailyLimit(bySteps: -1); return .handled }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Daily limit, \(limit > 0 ? UsageFormatting.full(limit) + " tokens" : "no limit")")
            .accessibilityAdjustableAction { direction in
                usage.adjustDailyLimit(bySteps: direction == .increment ? 1 : -1)
            }
            .accessibilityAction(named: "Remove the limit") { usage.clearDailyLimit() }
            .help("Drag the limit line, or drag on the chart to set one. Double-click, or press Delete, for no limit. Arrow keys move it in steps of 10,000 tokens.")
            .accessibilityIdentifier("settings.usage.chart")

            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if let first = summary.days.first {
                        Text(dayShortLabel(first.day))
                            .foregroundStyle(Color.ctx(.secondary))
                    }
                    if let last = summary.days.last {
                        Text("today, \(UsageFormatting.compact(last.tokens))")
                            .foregroundStyle(Color.ctx(.text))
                            .frame(width: 90, alignment: .trailing)
                            .offset(x: min(proxy.size.width * Double(summary.days.count) / Double(monthDays) - 90 + 12.4,
                                           proxy.size.width - 90))
                    }
                }
                .font(.system(size: 13))
            }
            .frame(height: 20)
        }
    }

    private func bar(_ dayTotal: UsageDayTotal, isToday: Bool, maxValue: Int) -> some View {
        let fraction = maxValue > 0 ? Double(dayTotal.tokens) / Double(maxValue) : 0
        let height = max(dayTotal.tokens > 0 ? 2 : 1, CGFloat(fraction) * Self.chartHeight)
        return RoundedRectangle(cornerRadius: 2)
            .fill(isToday ? Color.ctx(.accent) : Color.ctx(.accent).opacity(0.57))
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(isToday ? "Today" : "Day"), \(dayLongLabel(dayTotal.day)), \(UsageFormatting.full(dayTotal.tokens)) tokens")
    }

    private func limitDrag(_ usage: UsageTabModel, summary: UsageMonthSummary) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if !draggingLimit {
                    // Freeze the scale (with headroom above the
                    // current line) before the first step, and keep
                    // it for the whole drag. Only a drag that starts
                    // on the line moves it.
                    let scale = UsageFormatting.dragScale(
                        dayTokens: summary.days.map(\.tokens),
                        dailyLimit: usage.usage.dailyLimit
                    )
                    let line = UsageFormatting.limitY(
                        forLimit: usage.usage.dailyLimit, chartHeight: Double(Self.chartHeight), scale: scale
                    )
                    guard UsageFormatting.dragStartsLimit(
                        startY: Double(value.startLocation.y), limit: usage.usage.dailyLimit,
                        chartHeight: Double(Self.chartHeight), scale: scale
                    ) else { return }
                    dragStartY = usage.usage.dailyLimit > 0 ? line : Double(value.startLocation.y)
                    frozenDragScale = scale
                    panel.beginSlider("usage.dailyLimit")
                    draggingLimit = true
                }
                guard let scale = frozenDragScale else { return }
                let tokens = UsageFormatting.dailyLimit(
                    atY: dragStartY + Double(value.translation.height),
                    chartHeight: Double(Self.chartHeight),
                    scale: scale
                )
                panel.updateSlider("usage.dailyLimit", Double(tokens))
                usage.settingsChanged()
            }
            .onEnded { _ in
                if draggingLimit {
                    panel.endSlider("usage.dailyLimit")
                    draggingLimit = false
                    frozenDragScale = nil
                    usage.settingsChanged()
                }
            }
    }

    // MARK: - Choices at the limit

    @ViewBuilder
    private func controls(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("At the daily limit")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.ctx(.text))
                .frame(height: 21, alignment: .leading)
                .padding(.top, 26)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                highlighted("usage.atLimit") {
                    VStack(alignment: .leading, spacing: 10) {
                        choice("Pause background work, keep suggestions and questions", .pauseBackground, usage)
                        choice("Pause everything", .pauseAll, usage)
                        choice("Only tell me", .warnOnly, usage)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("At the daily limit")
                    .accessibilityIdentifier("settings.usage.atLimit")
                }
            }
            .padding(.top, 9)
            highlighted("usage.askOver") {
                askOverRow(usage)
            }
            .padding(.top, 22)
        }
    }

    private func choice(_ title: String, _ value: AtLimit, _ usage: UsageTabModel) -> some View {
        CtxMarkRow(kind: .radio, title: title, detail: nil, chosen: panel.settings.usage.atLimit == value) {
            usage.setAtLimit(value)
        }
        .frame(height: 24, alignment: .topLeading)
    }

    @ViewBuilder
    private func askOverRow(_ usage: UsageTabModel) -> some View {
        let on = panel.settings.usage.askOver > 0
        HStack(spacing: 0) {
            CtxMarkRow(
                kind: .checkbox,
                title: on ? "Ask me before any one job over"
                    : "Ask me before any one job over \(UsageFormatting.compact(100_000)) tokens",
                detail: nil, chosen: on
            ) {
                usage.setAskOver(on ? 0 : 100_000)
            }
            .fixedSize()
            .accessibilityIdentifier("settings.usage.askOverToggle")
            .accessibilityLabel("Ask me before any one job over this many tokens")
            .accessibilityValue(on ? "On, \(UsageFormatting.full(panel.settings.usage.askOver)) tokens" : "Off")
            if on {
                // Looks like words in the sentence; a click makes it a field.
                ZStack(alignment: .leading) {
                    Text(askOverText.isEmpty ? "100k" : askOverText).hidden()
                    TextField("100k", text: $askOverText)
                        .textFieldStyle(.plain)
                }
                .padding(.leading, -2)
                .padding(.trailing, 1)
                .font(.system(size: 16))
                .foregroundStyle(Color.ctx(.text))
                .fixedSize()
                .focused($askFocused)
                .onSubmit { commitAskOver() }
                .accessibilityIdentifier("settings.usage.askOverField")
                .accessibilityLabel("Tokens before asking")
                Text("tokens")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.ctx(.text))
            }
        }
        .frame(height: 24, alignment: .topLeading)
    }

    // MARK: - Right column

    @ViewBuilder
    private func rightColumn(_ usage: UsageTabModel, showJobs: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showJobs, let summary = usage.summary {
                byJob(summary)
                recent(summary)
                if let line = usage.cacheLine {
                    Text(line.replacingOccurrences(of: ", so", with: ",\nso"))
                        .font(.system(size: 15))
                        .foregroundStyle(Color.ctx(.secondary))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 24)
                }
            }
            Spacer(minLength: 16)
            pauseAndExport(usage)
                .padding(.bottom, 26)
        }
        .frame(maxWidth: Board.rightWidth, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func byJob(_ summary: UsageMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("By job")
                .font(.system(size: 24, design: .serif))
                .foregroundStyle(Color.ctx(.text))
                .frame(height: 34, alignment: .leading)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            let largest = summary.jobs.first?.tokens ?? 0
            VStack(alignment: .leading, spacing: 16) {
                ForEach(summary.jobs, id: \.jobRaw) { job in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(UsageFormatting.jobTitle(raw: job.jobRaw))
                                .foregroundStyle(Color.ctx(.text))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(UsageFormatting.compact(job.tokens))
                                .foregroundStyle(Color.ctx(.text))
                                .monospacedDigit()
                                .frame(width: 90, alignment: .trailing)
                            // A price only where one is known; never a guess.
                            Text(UsageFormatting.jobCost(micros: job.costMicros))
                                .foregroundStyle(Color.ctx(.secondary))
                                .lineLimit(1)
                                .frame(width: 70, alignment: .trailing)
                        }
                        .font(.system(size: 15))
                        .frame(height: 22)
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3).fill(Color.ctx(.panel))
                                if largest > 0 {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.ctx(.accent).opacity(0.57))
                                        .frame(width: proxy.size.width * CGFloat(job.tokens) / CGFloat(largest))
                                }
                            }
                        }
                        .frame(height: 5)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(UsageFormatting.jobTitle(raw: job.jobRaw)), \(UsageFormatting.full(job.tokens)) tokens, \(UsageFormatting.costWords(micros: job.costMicros))")
                }
            }
            .padding(.top, 15)
            Rectangle()
                .fill(Color.ctx(.line))
                .frame(height: 1)
                .padding(.top, 27)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func recent(_ summary: UsageMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Just now")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.ctx(.text))
                .frame(height: 21, alignment: .leading)
                .padding(.top, 15)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(summary.recent.prefix(4), id: \.id) { call in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(UsageFormatting.timeString(at: call.at, day: call.day))
                            .foregroundStyle(Color.ctx(.secondary))
                            .frame(width: 82, alignment: .leading)
                        Text(UsageFormatting.recentTitle(jobRaw: call.jobRaw, outcome: call.outcome))
                            .foregroundStyle(Color.ctx(.text))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(UsageFormatting.callSize(call.total))
                            .foregroundStyle(Color.ctx(.secondary))
                            .monospacedDigit()
                    }
                    .font(.system(size: 15))
                    .frame(height: 22)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(UsageFormatting.timeString(at: call.at, day: call.day)), "
                            + "\(UsageFormatting.recentTitle(jobRaw: call.jobRaw, outcome: call.outcome)), "
                            + "\(UsageFormatting.full(call.total)) tokens"
                    )
                }
            }
            .padding(.top, 9)
        }
    }

    // MARK: - Pause and export

    @ViewBuilder
    private func pauseAndExport(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if panel.settings.usage.paused {
                Text("Background work and questions wait until you start it again. A job you start will say so where you started it.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ctx(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                highlighted("usage.paused") {
                    Button {
                        usage.setPaused(!panel.settings.usage.paused)
                    } label: {
                        Text(panel.settings.usage.paused ? "Start it again" : "Pause all of it")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.ctxOutline)
                    .frame(width: 150)
                    .accessibilityIdentifier("settings.usage.paused")
                    .accessibilityLabel(panel.settings.usage.paused ? "Start it again" : "Pause all of it")
                    .accessibilityValue(panel.settings.usage.paused ? "Paused" : "Running")
                }
                Button { export(usage) } label: { Text("Export CSV").frame(maxWidth: .infinity) }
                    .buttonStyle(.ctxOutline)
                    .frame(width: 130)
                    .disabled(usage.state != .loaded)
                    .accessibilityIdentifier("settings.usage.export")
                    .accessibilityLabel("Export usage as CSV")
                if exportFailed {
                    Text("Couldn't write the CSV file.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.ctx(.secondary))
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func export(_ usage: UsageTabModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "usage.csv"
        panel.message = "Export Context's own usage counts (ids and numbers only)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            exportFailed = await !usage.exportCSV(to: url)
        }
    }

    // MARK: - Helpers

    private func highlighted<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, panel.highlightedID == id ? 8 : 0)
            .padding(.vertical, panel.highlightedID == id ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.ctxAccent.opacity(panel.highlightedID == id ? 0.18 : 0))
            )
    }

    // Day strings are local calendar days, formatted in GMT (where
    // they were parsed) so a late-evening zone cannot shift them
    // into the previous month or day.
    private func monthName(_ summary: UsageMonthSummary) -> String {
        guard let first = summary.days.first, let date = dayDate(first.day) else { return "this month" }
        return gmtFormatter("MMMM").string(from: date)
    }

    private func monthLength(_ summary: UsageMonthSummary) -> Int {
        guard let first = summary.days.first, let date = dayDate(first.day) else { return summary.days.count }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar.range(of: .day, in: .month, for: date)?.count ?? summary.days.count
    }

    private func dayShortLabel(_ day: String) -> String {
        guard let date = dayDate(day) else { return day }
        return gmtFormatter("MMM d").string(from: date)
    }

    private func dayLongLabel(_ day: String) -> String {
        guard let date = dayDate(day) else { return day }
        return gmtFormatter("MMMM d").string(from: date)
    }

    private func gmtFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }

    private func dayDate(_ day: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: day)
    }
}
