import ContextDomain
import SwiftUI

/// The AIs tab: what each AI may do, in the person's words. One row per
/// AI the person has decided about and per AI that has made a turn in
/// this vault. Only the level, the trusted-edits switch, adding or
/// removing a name, and what no AI ever sees live here; nothing else on the drawn screen is backed
/// yet, so nothing else is shown.
struct AIsTabView: View {
    @Bindable var model: SettingsPanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            highlighted("ais.known") {
                VStack(alignment: .leading, spacing: 12) {
                    sectionCaption("What each AI may do")
                    if model.aiRows.isEmpty {
                        Text("No AIs are listed yet. One that makes a turn here joins this list on Reads.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.aiRows) { row in
                        aiRow(row)
                    }
                }
            }

            highlighted("ais.trustedEditsSaveRightAway") {
                trustedRow
            }

            highlighted("ais.noAIEverSees") {
                HiddenListRow(model: model)
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionCaption("Add an AI")
                HStack(spacing: 8) {
                    TextField("The name it calls itself, like claude-code", text: $model.aiNameDraft)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("settings.ais.newName")
                        .accessibilityLabel("Name of the AI to add")
                        .onSubmit { model.addAI(model.aiNameDraft) }
                    Button("Add") { model.addAI(model.aiNameDraft) }
                        .accessibilityIdentifier("settings.ais.add")
                        .accessibilityLabel("Add AI")
                }
                if let error = model.aiNameError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("A new AI starts on Reads.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("An AI says its own name, so this guards against mistakes, not against a program that lies.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { model.refreshTurnAgentNames() }
    }

    private var trustedRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SettingsPanelModel.title(for: "ais.trustedEditsSaveRightAway"))
                    .font(.system(size: 16))
                Text(model.effectiveTrustedEditsSaveRightAway
                    ? "With one undo"
                    : "Each change waits for your OK")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(
                SettingsPanelModel.title(for: "ais.trustedEditsSaveRightAway"),
                isOn: Binding(
                    get: { model.effectiveTrustedEditsSaveRightAway },
                    set: { model.setTrustedEditsSaveRightAway($0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityIdentifier("settings.ais.trustedEditsSaveRightAway")
            .accessibilityLabel(SettingsPanelModel.title(for: "ais.trustedEditsSaveRightAway"))
        }
    }

    private func aiRow(_ row: SettingsPanelModel.AIRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                Text(row.name)
                    .font(.system(size: 16))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel(row.name)
                Spacer(minLength: 12)
                Picker(
                    row.name,
                    selection: Binding(
                        get: { row.level },
                        set: { model.setAILevel(row.name, $0) }
                    )
                ) {
                    ForEach(AILevel.allCases, id: \.self) { level in
                        Text(SettingsPanelModel.aiLevelTitle(level))
                            .tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 238)
                .accessibilityIdentifier("settings.ais.\(row.name).level")
                .accessibilityLabel("\(row.name): what it may do")
                .accessibilityHint(SettingsPanelModel.aiRowMeaning(
                    row,
                    trustedEditsSaveRightAway: model.effectiveTrustedEditsSaveRightAway
                ))
            }
            HStack(alignment: .firstTextBaseline) {
                Text(SettingsPanelModel.aiRowMeaning(
                    row,
                    trustedEditsSaveRightAway: model.effectiveTrustedEditsSaveRightAway
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                if row.isKnown {
                    Button("Remove") { model.removeAI(row.name) }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("settings.ais.\(row.name).remove")
                        .accessibilityLabel("Remove \(row.name), back on Reads")
                }
            }
        }
    }

    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
    }

    private func highlighted<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, model.highlightedID == id ? 8 : 0)
            .padding(.vertical, model.highlightedID == id ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.ctxAccent.opacity(model.highlightedID == id ? 0.18 : 0))
            )
    }
}
