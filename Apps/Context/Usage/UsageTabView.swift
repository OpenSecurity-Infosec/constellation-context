import AppKit
import ContextDomain
import ContextMeter
import SwiftUI

/// The Usage tab (card M3): this month's total, one bar a day with
/// a draggable daily-limit line, what happens at the limit, the
/// ask-before line, tokens by job, the last calls, the pause
/// switch and the CSV export. Layout follows the single-column
/// panel, not the screen's two columns. Views only present: every
/// number comes from `UsageTabModel`, every change goes through
/// the settings panel model.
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
                    .foregroundStyle(.secondary)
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
            if !askFocused { askOverText = UsageFormatting.full(value) }
        }
        .onChange(of: askFocused) { _, focused in
            if !focused { commitAskOver() }
        }
    }

    private func syncAskText() {
        askOverText = UsageFormatting.full(panel.settings.usage.askOver)
    }

    private func commitAskOver() {
        let digits = askOverText.filter { $0.isNumber }
        // Typing 0 means "Never ask". Otherwise the field being gone
        // (toggled off) or emptied just puts the saved value back.
        if digits == "0" {
            panel.setAskOver(0)
        } else if panel.settings.usage.askOver > 0, let value = Int(digits) {
            panel.setAskOver(value)
        }
        askOverText = UsageFormatting.full(panel.settings.usage.askOver)
    }

    // MARK: - Sections

    @ViewBuilder
    private func content(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            header(usage)
            controls(usage)
            if usage.state == .loaded, let summary = usage.summary, !summary.isEmpty {
                byJob(summary)
                recent(summary)
            }
            pauseAndExport(usage)
        }
    }

    @ViewBuilder
    private func header(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch usage.state {
            case .loading:
                Text("Reading this month's usage…")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            case .unknown:
                Text("Context can't read its usage totals yet, so this month's total is unknown.")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            case .loaded:
                if let summary = usage.summary, !summary.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(UsageFormatting.compact(summary.totalTokens))
                            .font(.system(size: 44))
                        Text("tokens in \(monthName(summary)), \(UsageFormatting.costWords(micros: summary.costMicros))")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    Text("Only its own work. What Servitor or Claude Code use is theirs.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    if let line = usage.estimatedLine {
                        Text(line)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    if let line = usage.cacheLine {
                        Text(line)
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    chart(usage, summary)
                } else {
                    Text("Nothing used this month yet.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
            }
            if let line = usage.atLimitLine {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.usage.atLimitLine")
            }
        }
    }

    // MARK: - Chart

    private static let chartHeight: CGFloat = 150

    @ViewBuilder
    private func chart(_ usage: UsageTabModel, _ summary: UsageMonthSummary) -> some View {
        let limit = usage.usage.dailyLimit
        // While dragging, the scale frozen at the drag's start
        // stands (with its headroom above the line); between drags
        // the chart scale with the same headroom, so the line sits
        // where the drag will pick it up.
        let maxValue = frozenDragScale
            ?? UsageFormatting.dragScale(dayTokens: summary.days.map(\.tokens), dailyLimit: limit)
        VStack(alignment: .leading, spacing: 6) {
            Text(limit > 0 ? "daily limit, \(UsageFormatting.compact(limit))" : "No limit")
                .font(.system(size: 13))
                .foregroundStyle(limit > 0 ? Color.ctxWarning : Color.secondary)
                .accessibilityIdentifier("settings.usage.dailyLimitLabel")
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(summary.days.enumerated()), id: \.offset) { index, dayTotal in
                        bar(dayTotal, isToday: index == summary.days.count - 1, maxValue: maxValue)
                    }
                }
                if limit > 0 {
                    Rectangle()
                        .fill(Color.ctxWarning)
                        .frame(height: 1)
                        .frame(maxWidth: .infinity)
                        .offset(y: -Double(limit) / Double(maxValue) * Double(Self.chartHeight))
                }
                Rectangle()
                    .fill(Color.secondary.opacity(0.6))
                    .frame(height: 1)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: Self.chartHeight)
            .contentShape(Rectangle())
            .gesture(limitDrag(usage, summary: summary))
            .onTapGesture { chartFocused = true }
            .focusable()
            .focused($chartFocused)
            .onKeyPress(.upArrow) { usage.adjustDailyLimit(bySteps: 1); return .handled }
            .onKeyPress(.rightArrow) { usage.adjustDailyLimit(bySteps: 1); return .handled }
            .onKeyPress(.downArrow) { usage.adjustDailyLimit(bySteps: -1); return .handled }
            .onKeyPress(.leftArrow) { usage.adjustDailyLimit(bySteps: -1); return .handled }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Daily limit, \(limit > 0 ? UsageFormatting.full(limit) + " tokens" : "no limit")")
            .accessibilityAdjustableAction { direction in
                usage.adjustDailyLimit(bySteps: direction == .increment ? 1 : -1)
            }
            .help("Drag the limit line, or use the arrow keys. Steps of 10,000 tokens.")
            .accessibilityIdentifier("settings.usage.chart")

            HStack {
                if let first = summary.days.first {
                    Text(dayShortLabel(first.day))
                }
                Spacer()
                if let last = summary.days.last {
                    Text("today, \(UsageFormatting.compact(last.tokens))")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.primary)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
    }

    private func bar(_ dayTotal: UsageDayTotal, isToday: Bool, maxValue: Int) -> some View {
        let fraction = maxValue > 0 ? Double(dayTotal.tokens) / Double(maxValue) : 0
        let height = max(dayTotal.tokens > 0 ? 2 : 1, CGFloat(fraction) * Self.chartHeight)
        return RoundedRectangle(cornerRadius: 2)
            .fill(isToday ? Color(nsColor: .controlAccentColor) : Color.secondary.opacity(0.55))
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
                    guard abs(Double(value.startLocation.y) - line) <= 12 else { return }
                    dragStartY = line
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

    // MARK: - Limits

    @ViewBuilder
    private func controls(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            highlighted("usage.dailyLimit") {
                HStack {
                    Text("Daily limit")
                        .font(.system(size: 16))
                    Spacer()
                    Button("−") { usage.adjustDailyLimit(bySteps: -1) }
                        .buttonStyle(.bordered)
                        .disabled(usage.usage.dailyLimit <= 0)
                        .accessibilityIdentifier("settings.usage.dailyLimitMinus")
                        .accessibilityLabel("Decrease daily limit by 10,000 tokens")
                    Text(usage.dailyLimitWords)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(minWidth: 110, alignment: .trailing)
                    Button("+") { usage.adjustDailyLimit(bySteps: 1) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("settings.usage.dailyLimitPlus")
                        .accessibilityLabel("Increase daily limit by 10,000 tokens")
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionCaption("At the daily limit")
                highlighted("usage.atLimit") {
                    Picker(
                        "At the daily limit",
                        selection: Binding(
                            get: { panel.settings.usage.atLimit },
                            set: { usage.setAtLimit($0) }
                        )
                    ) {
                        Text("Pause background work, keep suggestions and questions").tag(AtLimit.pauseBackground)
                        Text("Pause everything").tag(AtLimit.pauseAll)
                        Text("Only tell me").tag(AtLimit.warnOnly)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .accessibilityIdentifier("settings.usage.atLimit")
                    .accessibilityLabel("At the daily limit")
                }
            }

            highlighted("usage.askOver") {
                HStack(spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { panel.settings.usage.askOver > 0 },
                        set: { on in
                            if on {
                                usage.setAskOver(panel.settings.usage.askOver > 0 ? panel.settings.usage.askOver : 100_000)
                            } else {
                                usage.setAskOver(0)
                            }
                        }
                    )) {
                        Text("Ask me before any one job over")
                            .font(.system(size: 15))
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("settings.usage.askOverToggle")
                    .accessibilityLabel("Ask me before any one job over this many tokens")
                    if panel.settings.usage.askOver > 0 {
                        TextField("100,000", text: $askOverText)
                            .frame(width: 92)
                            .focused($askFocused)
                            .onSubmit { commitAskOver() }
                            .accessibilityIdentifier("settings.usage.askOverField")
                            .accessibilityLabel("Tokens before asking")
                        Text("tokens")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Never ask")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - By job and just now

    @ViewBuilder
    private func byJob(_ summary: UsageMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("By job")
                .font(.system(size: 24, design: .serif))
                .accessibilityAddTraits(.isHeader)
            let largest = summary.jobs.first?.tokens ?? 0
            ForEach(summary.jobs, id: \.jobRaw) { job in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(UsageFormatting.jobTitle(raw: job.jobRaw))
                            .font(.system(size: 15))
                        Spacer()
                        Text(UsageFormatting.compact(job.tokens))
                            .font(.system(size: 15))
                            .frame(width: 64, alignment: .trailing)
                            .monospacedDigit()
                        Text(job.costMicros.map { UsageFormatting.dollars(micros: $0) } ?? "some prices unknown")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .frame(width: 148, alignment: .trailing)
                    }
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.secondary.opacity(0.18))
                            .frame(height: 5)
                        if largest > 0 {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.secondary.opacity(0.6))
                                .frame(width: 440 * CGFloat(job.tokens) / CGFloat(largest), height: 5)
                        }
                    }
                    .frame(maxWidth: 440, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(UsageFormatting.jobTitle(raw: job.jobRaw)), \(UsageFormatting.full(job.tokens)) tokens, \(UsageFormatting.costWords(micros: job.costMicros))")
            }
        }
    }

    @ViewBuilder
    private func recent(_ summary: UsageMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Just now")
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(summary.recent.prefix(4), id: \.id) { call in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(UsageFormatting.timeString(at: call.at, day: call.day))
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 76, alignment: .leading)
                    Text(UsageFormatting.recentTitle(jobRaw: call.jobRaw, outcome: call.outcome))
                        .font(.system(size: 15))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(UsageFormatting.compact(call.total))
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "\(UsageFormatting.timeString(at: call.at, day: call.day)), "
                        + "\(UsageFormatting.recentTitle(jobRaw: call.jobRaw, outcome: call.outcome)), "
                        + "\(UsageFormatting.full(call.total)) tokens"
                )
            }
        }
    }

    // MARK: - Pause and export

    @ViewBuilder
    private func pauseAndExport(_ usage: UsageTabModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            highlighted("usage.paused") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Pause all of it")
                            .font(.system(size: 16))
                        Spacer()
                        Toggle("Pause all of it", isOn: Binding(
                            get: { panel.settings.usage.paused },
                            set: { usage.setPaused($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("settings.usage.paused")
                        .accessibilityLabel("Pause all of it")
                    }
                    if panel.settings.usage.paused {
                        Text("Background work and questions wait until you switch this off. A job you start will say so where you started it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Export CSV") { export(usage) }
                    .buttonStyle(.bordered)
                    .disabled(usage.state != .loaded)
                    .accessibilityIdentifier("settings.usage.export")
                    .accessibilityLabel("Export usage as CSV")
                if exportFailed {
                    Text("Couldn't write the CSV file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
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

    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
    }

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
