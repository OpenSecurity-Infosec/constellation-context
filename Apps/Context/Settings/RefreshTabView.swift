import AppKit
import ContextDomain
import ContextStore
import SwiftUI

/// What the Refresh tab asks of the rest of the app. Empty in tests, which
/// bring their own.
@MainActor
struct RefreshHooks {
    var states: () async -> [RefreshJobState] = { [] }
    var runNow: (String) async -> Void = { _ in }
    /// Makes the note a job writes in and shows it.
    var makeNote: () -> Void = {}
    var openNote: (String) -> Void = { _ in }
    /// Without a battery there is nothing to choose about power.
    var hasBattery = false

    static var live: RefreshHooks {
        RefreshHooks(
            states: { await RefreshCenter.current?.states() ?? [] },
            runNow: { await RefreshCenter.current?.runNow($0) },
            makeNote: {
                guard let controller = WritingHooks.controller, case .note(let id)? = controller.apply(.createNote(.scratch, text: VoiceJob.newNote)),
                      let url = controller.workspace.store(for: .scratch).file(id: id)?.url, let path = controller.workspace.turnPath(of: url) else { return }
                _ = controller.showNote(path: path)
            },
            openNote: { _ = WritingHooks.controller?.showNote(path: $0) },
            hasBattery: Power.hasBattery)
    }
}

extension SettingsPanelModel {
    func refreshRule(_ job: String) -> ResolvedRefresh { settings.refresh.resolved(job) }

    func loadRefreshJobs() async {
        refreshJobs = await refresh.states()
        if !refreshJobs.contains(where: { $0.id == selectedRefresh }) { selectedRefresh = refreshJobs.first?.id }
    }

    /// The person has never chosen, and the job is off until they do.
    func isRefreshNew(_ job: String) -> Bool { settings.refresh.jobs[job]?.paused == nil && refreshRule(job).paused }

    func setRefresh(_ job: String, _ when: RefreshWhen) { setText(SettingsContributions.refreshID(job, "when"), RefreshWords.code(when)) }
    func setRefresh(_ job: String, _ field: String, _ value: Bool) { setBool(SettingsContributions.refreshID(job, field), value) }
    func setRefresh(_ job: String, _ field: String, _ value: Int) { setNumber(SettingsContributions.refreshID(job, field), Double(value)) }
}

/// Refresh, as the canvas draws it: what Context does again by itself, first
/// what asks a model and then what doesn't, and on the right when the chosen
/// one runs, what it may use and how its last five runs went. Only jobs that
/// are really there have a row.
struct RefreshTabView: View {
    @Bindable var model: SettingsPanelModel

    private var words: RefreshWords { RefreshWords(now: model.now()) }
    private var chosen: RefreshJobState? { model.refreshJobs.first { $0.id == model.selectedRefresh } ?? model.refreshJobs.first }

    var body: some View {
        SettingsColumns(leftExtra: 16) {
            left
        } right: {
            if let chosen { panel(chosen) }
        } rightFoot: {
            if let chosen { buttons(chosen) }
        }
        .task { await model.loadRefreshJobs() }
        .onReceive(NotificationCenter.default.publisher(for: RefreshCenter.changed).receive(on: RunLoop.main)) { _ in reload() }
        // The person comes back from the note, where they kept its changes.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { if $0.object is SettingsNSWindow { reload() } }
    }

    private func reload() { Task { await model.loadRefreshJobs() } }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "What refreshes, and when").frame(height: 40, alignment: .leading).offset(y: -2)
            Spacer().frame(height: 18)
            section("Uses a model", model.refreshJobs.filter(\.usesModel))
            section("Doesn\u{2019}t", model.refreshJobs.filter { !$0.usesModel })
            Text("Everything is checked first by date and fingerprint.\nIf nothing changed, no model is asked.")
                .ctxLine(15, .secondary).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)
        }
        .settingHighlight(model, "refresh.jobs")
    }

    @ViewBuilder private func section(_ title: String, _ jobs: [RefreshJobState]) -> some View {
        if !jobs.isEmpty {
            CtxSectionLabel(text: title).frame(height: 20, alignment: .leading)
            Spacer().frame(height: 2)
            ForEach(jobs) { job in row(job).padding(.bottom, 6) }
            Spacer().frame(height: 18)
        }
    }

    static func glyph(_ job: String) -> SettingsGlyph {
        switch job {
        case "voice": .pencil
        case "skills": .star
        case "linkedNotes", "summarize": .document
        case "embed": .search
        default: .clock
        }
    }

    private func row(_ job: RefreshJobState) -> some View {
        let picked = job.id == chosen?.id, rule = model.refreshRule(job.id)
        let next = words.next(job, rule), old = words.old(job, rule), cost = words.cost(job, rule)
        return Button { model.selectedRefresh = job.id } label: {
            HStack(spacing: 14) {
                SettingsGlyphShape(glyph: Self.glyph(job.id), color: Color.ctx(picked ? .accent : .secondary))
                VStack(alignment: .leading, spacing: 0) {
                    Text(job.title).ctxLine(16).lineLimit(1).truncationMode(.middle).frame(height: 24, alignment: .leading)
                    Text(old ?? words.plan(job, rule)).ctxLine(14, old == nil ? .secondary : .live).lineLimit(1).frame(height: 20, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(next).ctxLine(14, .secondary).lineLimit(1).frame(height: 24, alignment: .trailing)
                    Text(cost).ctxLine(14, job.usesModel ? .live : .good).lineLimit(1).frame(height: 20, alignment: .trailing)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(picked ? Color.ctx(.selected) : Color.clear))
            .contentShape(Rectangle())
            .ctxFocusRing(radius: 9)
        }
        .buttonStyle(.plain)
        .padding(.leading, -14)
        .padding(.trailing, -16)
        .accessibilityIdentifier("settings.refresh.job.\(job.id)")
        .accessibilityLabel([job.title, old ?? words.plan(job, rule), next, cost].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(picked ? [.isSelected] : [])
    }

    // MARK: Right

    private func panel(_ job: RefreshJobState) -> some View {
        let rule = model.refreshRule(job.id)
        return VStack(alignment: .leading, spacing: 0) {
            SettingsAsideTitle(title: job.title)
            Text(job.about).ctxLine(15, .secondary).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 23, alignment: .leading).padding(.top, 4)
            standing(job)
            Spacer().frame(height: 25)
            SettingsBlockLabel(text: "When")
            Spacer().frame(height: 7)
            whenBoxes(job, rule)
            onlyIf(job, rule)
            Spacer().frame(height: 25)
            if !rule.when.isAfterChange {
                choice("Mark it old after", RefreshWords.oldAfter(rule.oldAfterHours), id: "oldAfter", options: RefreshWords.oldAfterChoices, title: { RefreshWords.oldAfter($0) }) {
                    model.setRefresh(job.id, "oldAfterHours", $0)
                }
            }
            if job.usesModel {
                choice("Most it may use each time", RefreshWords.tokens(rule.maxTokens), id: "maxTokens", options: RefreshWords.maxTokensChoices, title: { RefreshWords.tokens($0) }) {
                    model.setRefresh(job.id, "maxTokens", $0)
                }
            }
            lastFive(job)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .id(job.id)
    }

    /// Why it waits or what it needs, and what to do about it.
    @ViewBuilder private func standing(_ job: RefreshJobState) -> some View {
        if let sentence = words.standing(job) {
            VStack(alignment: .leading, spacing: 4) {
                Text(sentence).ctxLine(15, .live).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.refresh.standing")
                if job.changesNote, let note = job.note {
                    if let path = note.path {
                        if note.held > 0 { link("Open the note", "openNote") { model.refresh.openNote(path) } }
                    } else {
                        link("Make the note", "makeNote") { model.refresh.makeNote() }
                    }
                }
            }
            .padding(.top, 10)
        }
    }

    private func link(_ title: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).ctxLine(15, .accent) }
            .buttonStyle(.plain).ctxFocusRing(radius: 4)
            .accessibilityIdentifier("settings.refresh.\(id)")
    }

    private func whenBoxes(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> some View {
        // One that was written into the file by hand is shown as well.
        let kinds = job.times.contains { words.kind($0) == words.kind(rule.when) } ? job.times : [rule.when] + job.times
        return HStack(spacing: 12) {
            box(words.kind(rule.when), id: "when", label: "When it runs") {
                ForEach(Array(kinds.enumerated()), id: \.offset) { _, kind in
                    Button(words.kind(kind)) { model.setRefresh(job.id, rule.when.hour.map(kind.at) ?? kind) }
                }
            }
            if let hour = rule.when.hour {
                box(words.hour(hour), id: "hour", label: "At what time") {
                    ForEach(0..<24, id: \.self) { hour in
                        Button(words.hour(hour)) { model.setRefresh(job.id, rule.when.at(hour)) }
                    }
                }
            }
        }
        .frame(maxWidth: rule.when.hour == nil ? 212 : 440, alignment: .leading)
    }

    private func box(_ text: String, id: String, label: String, @ViewBuilder _ choices: () -> some View) -> some View {
        Menu(content: choices) {
            Text(text).ctxLine(15).lineLimit(1)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.ctx(.window)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .ctxFocusRing(radius: 9)
        .accessibilityIdentifier("settings.refresh.\(id)")
        .accessibilityLabel(label)
        .accessibilityValue(text)
    }

    @ViewBuilder private func onlyIf(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> some View {
        let changed = !rule.when.isAfterChange
        if changed || model.refresh.hasBattery || job.changesNote {
            Spacer().frame(height: 24)
            SettingsBlockLabel(text: "Only if")
            Spacer().frame(height: 8)
            VStack(alignment: .leading, spacing: 10) {
                if changed { check("Something it reads has changed", rule.onlyIfChanged) { model.setRefresh(job.id, "onlyIfChanged", !rule.onlyIfChanged) } }
                if model.refresh.hasBattery { check("The Mac is plugged in", rule.onlyOnPower) { model.setRefresh(job.id, "onlyOnPower", !rule.onlyOnPower) } }
                if job.changesNote {
                    let minutes = rule.skipIfEditedWithinMinutes
                    check(minutes == 0 || minutes == 60 ? "I haven\u{2019}t edited it in the last hour" : "I haven\u{2019}t edited it in the last \(minutes) minutes", minutes > 0) {
                        model.setRefresh(job.id, "skipIfEditedWithinMinutes", minutes > 0 ? 0 : 60)
                    }
                }
            }
        }
    }

    private func check(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        CtxMarkRow(kind: .checkbox, title: title, detail: nil, chosen: on, action: action).frame(height: 24)
    }

    private func choice(_ title: String, _ current: String, id: String, options: [Int], title name: @escaping (Int) -> String, _ pick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            SettingsBlockLabel(text: title).accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                ForEach(options, id: \.self) { option in Button(name(option)) { pick(option) } }
            } label: {
                Text(current).ctxLine(15).lineLimit(1).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .ctxFocusRing(radius: 4)
            .accessibilityIdentifier("settings.refresh.\(id)")
            .accessibilityLabel(title)
            .accessibilityValue(current)
        }
        .frame(height: 22)
        .padding(.bottom, 12)
    }

    @ViewBuilder private func lastFive(_ job: RefreshJobState) -> some View {
        let lines = words.last(job)
        if !lines.isEmpty {
            Rectangle().fill(Color.ctx(.line)).frame(height: 1).padding(.top, 8).padding(.bottom, 15)
            SettingsBlockLabel(text: "Last five")
            Spacer().frame(height: 9)
            VStack(spacing: 8) {
                ForEach(lines) { line in
                    HStack(spacing: 0) {
                        Text(line.day).ctxLine(15).lineLimit(1).frame(width: 120, alignment: .leading)
                        Text(line.result).ctxLine(15, .secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(line.tokens).ctxLine(15, line.isFree ? .good : .secondary).lineLimit(1)
                    }
                    .frame(height: 22)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(line.day), \(line.result), \(line.tokens) tokens")
                }
            }
        }
    }

    private func buttons(_ job: RefreshJobState) -> some View {
        let paused = model.refreshRule(job.id).paused, hasNoNote = job.changesNote && job.note.map { $0.path == nil } == true
        return HStack(spacing: 10) {
            SettingsButton(title: job.isRunning ? "Running" : "Run now", width: 110) { Task { await model.refresh.runNow(job.id) } }
                .disabled(job.isRunning || hasNoNote)
                .accessibilityIdentifier("settings.refresh.run")
            SettingsButton(title: paused ? model.isRefreshNew(job.id) ? "Turn on" : "Resume" : "Pause", width: 90) { model.setRefresh(job.id, "paused", !paused) }
                .accessibilityIdentifier("settings.refresh.pause")
        }
        .frame(height: 34, alignment: .leading)
    }
}
