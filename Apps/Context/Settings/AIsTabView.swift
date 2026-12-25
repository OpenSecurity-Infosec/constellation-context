import ContextDomain
import SwiftUI

/// AIs, as the canvas draws it: each AI with read, suggest and write, what
/// a writing AI's change does, and what no AI ever sees on the left; the
/// chosen AI on the right. "Skills it gets", "Goes along with every
/// question", folders it may write in and Pause wait for their features.
struct AIsTabView: View {
    @Bindable var model: SettingsPanelModel
    @State private var adding = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        SettingsColumns(leftExtra: 16) {
            left
        } right: {
            right
        } rightFoot: {
            if let row = chosen, row.isKnown {
                SettingsButton(title: "Remove", width: 110) { model.removeAI(row.name) }
                    .accessibilityIdentifier("settings.ais.\(row.name).remove")
                    .accessibilityLabel("Remove \(row.name), back on Reads")
            }
        }
        .onAppear { model.refreshTurnAgentNames() }
    }

    private var chosen: SettingsPanelModel.AIRow? {
        model.aiRows.first { $0.name == model.selectedAI } ?? model.aiRows.first
    }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "Which AIs, and what they may do").frame(height: 40, alignment: .leading).offset(y: -2)
            Spacer().frame(height: 18)
            ViewThatFits(in: .horizontal) {
                table(showLast: true)
                table(showLast: false)
            }
            .settingHighlight(model, "ais.known")

            Spacer().frame(height: 14)
            addAnAI

            Spacer().frame(height: 30)
            SettingsBlockLabel(text: "When a writing AI changes something")
            Spacer().frame(height: 11)
            VStack(alignment: .leading, spacing: 10) {
                CtxMarkRow(
                    kind: .radio, title: "Save it, and show it as one undo", detail: nil,
                    chosen: model.effectiveTrustedEditsSaveRightAway
                ) { model.setTrustedEditsSaveRightAway(true) }
                .accessibilityIdentifier("settings.ais.trustedEditsSaveRightAway")
                CtxMarkRow(
                    kind: .radio, title: "Hold it until I press Keep", detail: nil,
                    chosen: !model.effectiveTrustedEditsSaveRightAway
                ) { model.setTrustedEditsSaveRightAway(false) }
                .accessibilityIdentifier("settings.ais.trustedEditsHold")
            }
            .settingHighlight(model, "ais.trustedEditsSaveRightAway")

            Spacer().frame(height: 26)
            HiddenListRow(model: model)
                .settingHighlight(model, "ais.noAIEverSees")
        }
    }

    /// The list with its heading. Where the window is too narrow for the
    /// "Last here" column, the column goes and the names keep their room.
    private func table(showLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("AI").ctxLine(13, .secondary).frame(maxWidth: .infinity, alignment: .leading)
                Text("May").ctxLine(13, .secondary).frame(width: 200, alignment: .leading)
                if showLast {
                    Text("Last here").ctxLine(13, .secondary).frame(width: 80, alignment: .trailing)
                }
            }
            .frame(height: 20)
            .accessibilityHidden(true)
            Spacer().frame(height: 4)
            VStack(alignment: .leading, spacing: 6) {
                if model.aiRows.isEmpty {
                    Text("No AIs yet. One that connects shows up here, on Reads.")
                        .ctxLine(15, .secondary).padding(.top, 8)
                }
                ForEach(model.aiRows) { row in aiRow(row, showLast: showLast) }
            }
        }
        .frame(minWidth: showLast ? 480 : 0)
    }

    @ViewBuilder private var addAnAI: some View {
        if adding {
            VStack(alignment: .leading, spacing: 6) {
                TextField("The name it calls itself, like claude-code", text: $model.aiNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit { if model.addAI(model.aiNameDraft) { adding = false } }
                    .onExitCommand { adding = false; model.aiNameError = nil; model.aiNameDraft = "" }
                    .frame(width: 360)
                    .accessibilityIdentifier("settings.ais.newName")
                    .accessibilityLabel("Name of the AI to add")
                if let error = model.aiNameError {
                    Text(error).ctxLine(14, .warn)
                }
            }
            .onAppear { nameFocused = true }
        } else {
            Button {
                adding = true
            } label: {
                Text("+ Add an AI").ctxLine(15, .secondary).frame(height: 22)
            }
            .buttonStyle(.plain)
            .ctxFocusRing(radius: 4)
            .accessibilityIdentifier("settings.ais.add")
            .accessibilityLabel("Add an AI by name")
        }
    }

    private func aiRow(_ row: SettingsPanelModel.AIRow, showLast: Bool) -> some View {
        let picked = row.name == chosen?.name
        return HStack(spacing: 0) {
            Circle().fill(Color.ctx(Self.tint(for: row.name))).frame(width: 10, height: 10)
                .padding(.trailing, 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name).ctxLine(16).lineLimit(1).truncationMode(.middle).frame(height: 24, alignment: .leading)
                Text(SettingsPanelModel.aiRowMeaning(row, trustedEditsSaveRightAway: model.effectiveTrustedEditsSaveRightAway))
                    .ctxLine(14, .secondary).lineLimit(1).frame(height: 20, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            HStack(spacing: 4) {
                ForEach(AILevel.allCases, id: \.self) { level in
                    levelButton(row, level)
                }
            }
            if showLast {
                Text(lastHere(row.name)).ctxLine(14, .secondary)
                    .frame(width: 80, alignment: .trailing)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.trailing, 2)
        .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(picked ? Color.ctx(.selected) : Color.clear)
                .contentShape(Rectangle())
                .onTapGesture { model.selectedAI = row.name }
        )
        .padding(.leading, -14)
        .padding(.trailing, -16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.name)
        .accessibilityAddTraits(picked ? [.isSelected] : [])
        .accessibilityAction(named: "Show \(row.name)") { model.selectedAI = row.name }
    }

    private func levelButton(_ row: SettingsPanelModel.AIRow, _ level: AILevel) -> some View {
        let on = row.level == level
        return Button {
            model.selectedAI = row.name
            model.setAILevel(row.name, level)
        } label: {
            Text(Self.verb(level)).ctxLine(14, on ? .text : .tertiary)
                .frame(width: 64, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(on ? Color.ctx(.panelRaised) : Color.clear)
                )
                .contentShape(Rectangle())
                .ctxFocusRing(radius: 7)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.ais.\(row.name).level.\(level.rawValue)")
        .accessibilityLabel("\(row.name): \(SettingsPanelModel.aiLevelTitle(level))")
        .accessibilityHint(SettingsPanelModel.aiLevelMeaning(level, trustedEditsSaveRightAway: model.effectiveTrustedEditsSaveRightAway))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// "read", "suggest", "write": the three words on the segments.
    static func verb(_ level: AILevel) -> String {
        switch level {
        case .reads: "read"
        case .suggests: "suggest"
        case .writes: "write"
        }
    }

    static func tint(for name: String) -> ThemeToken {
        let tints: [ThemeToken] = [.live, .accent, .good, .strategy]
        return tints[name.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % tints.count }]
    }

    private func lastHere(_ name: String) -> String {
        guard let date = model.agentActivity[name]?.last else { return "" }
        return Self.lastHereText(date, now: model.now())
    }

    /// "now", a time of day, "Yesterday", a weekday within the week, or a date.
    static func lastHereText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "now" }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now) ?? now) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day,
           (2...6).contains(days)
        {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: Right

    @ViewBuilder private var right: some View {
        if let row = chosen {
            let activity = model.agentActivity[row.name]
            VStack(alignment: .leading, spacing: 0) {
                SettingsAsideTitle(title: row.name, line: firstHere(activity))
                Spacer().frame(height: 25)
                SettingsBlockLabel(text: "It may")
                Spacer().frame(height: 7)
                Text(SettingsPanelModel.aiRowMeaning(row, trustedEditsSaveRightAway: model.effectiveTrustedEditsSaveRightAway))
                    .ctxLine(15).frame(height: 22, alignment: .leading)
                Text("Never what is under “No AI ever sees”")
                    .ctxLine(15, .secondary).frame(height: 22, alignment: .leading).padding(.top, 4)
                Spacer().frame(height: 28)
                Rectangle().fill(Color.ctx(.line)).frame(maxWidth: 440, minHeight: 1, maxHeight: 1).accessibilityHidden(true)
                Spacer().frame(height: 16)
                SettingsBlockLabel(text: "This week")
                Spacer().frame(height: 7)
                Text(week(activity)).ctxLine(15).frame(height: 22, alignment: .leading)
            }
            .frame(maxWidth: 440, alignment: .leading)
            .id(row.name)
        } else {
            SettingsAsideTitle(title: "AIs", line: "Pick one to see what it may do.")
        }
    }

    private func firstHere(_ activity: SettingsPanelModel.AIActivity?) -> String {
        guard let activity else { return "Hasn't made a turn here yet" }
        return "First here \(activity.first.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func week(_ activity: SettingsPanelModel.AIActivity?) -> String {
        guard let activity, activity.weekNotes > 0 || activity.weekUndone > 0 else { return "Nothing changed in your notes" }
        var line = "Wrote in \(activity.weekNotes) note\(activity.weekNotes == 1 ? "" : "s")"
        if activity.weekUndone > 0 { line += ", and you undid \(activity.weekUndone)" }
        return line
    }
}
