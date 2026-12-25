import ContextStore
import SwiftUI

/// "What the AIs changed": a list of turns at the left, one turn's notes
/// and changes at the right. The view never touches the disk; every
/// button calls the model, which goes through `Workspace.apply(.turn(…))`.
struct AIHistoryView: View {
    @Bindable var model: AIHistoryModel
    var onClose: () -> Void = { NSApp.keyWindow?.close() }

    @State private var expanded: Set<String> = []
    @FocusState private var detailFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What the AIs changed")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .accessibilityIdentifier("ai-history.title")
                .accessibilityAddTraits(.isHeader)
            Divider()
            if model.isEmpty {
                Text("No AI changes yet.")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .accessibilityIdentifier("ai-history.empty")
            } else {
                HStack(alignment: .top, spacing: 0) {
                    sidebar
                    Divider()
                    detail
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .frame(minWidth: 760, minHeight: 480)
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
        .onAppear { detailFocused = true }
        .onChange(of: model.selectedID) { _, _ in detailFocused = true }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: Binding(
            get: { model.selectedID },
            set: { model.select($0) }
        )) {
            ForEach(model.sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        rowView(row)
                            .tag(row.id)
                    }
                } header: {
                    Text(section.title)
                        .font(.system(size: 20, design: .serif))
                        .foregroundStyle(.primary)
                        .padding(.top, 10)
                }
            }
        }
        .listStyle(.plain)
        .frame(width: 340)
        .accessibilityIdentifier("ai-history.list")
    }

    private func rowView(_ row: AIHistoryModel.Row) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if row.isDamaged {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else {
                Text(row.agentInitial)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.secondary.opacity(0.25)))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.headline)
                    .font(.system(size: 16))
                    .lineLimit(2)
                Text(row.subline)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai-history.row.\(row.id)")
        .accessibilityLabel(row.isDamaged
            ? "Can't be read"
            : "\(row.agent ?? "AI"): \(row.headline). \(row.subline)")
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if model.selectedIsDamaged {
            Text("This turn's record can't be read, so there's nothing to press here.")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("ai-history.damagedDetail")
        } else if let turn = model.selectedTurn {
            turnDetail(turn)
        } else {
            Text("No AI changes yet.")
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func turnDetail(_ turn: AgentTurn) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.selectedRow?.headline ?? turn.id)
                    .font(.system(size: 22, design: .serif))
                    .accessibilityIdentifier("ai-history.detail.title")
                    .accessibilityAddTraits(.isHeader)
                if let asked = turn.asked, !asked.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("You asked \(turn.agent) to “\(asked)”")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                Text(model.selectedRow?.subline ?? "")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        conflictsView(turn)
                        ForEach(turn.paths, id: \.self) { path in
                            noteGroup(turn, path: path)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.selectedChangeKey) { _, key in
                    guard let key else { return }
                    withAnimation { proxy.scrollTo(key, anchor: .center) }
                }
            }
            .focusable()
            .focused($detailFocused)
            .onKeyPress(.downArrow) { model.moveChange(by: 1); return .handled }
            .onKeyPress(.upArrow) { model.moveChange(by: -1); return .handled }
            .onKeyPress(.return) {
                model.openSelectedChange()
                return .handled
            }
            .accessibilityIdentifier("ai-history.detail")

            if let status = model.status {
                Divider()
                Text(status)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("ai-history.status")
            }

            Divider()
            actionBar(turn)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func actionBar(_ turn: AgentTurn) -> some View {
        HStack(spacing: 10) {
            Button("Keep all") { model.keepAll() }
                .accessibilityIdentifier("ai-history.keepAll")
                .accessibilityLabel("Keep all waiting changes in this turn")
                .disabled(turn.waiting.isEmpty)
            Button("Drop all") { model.dropAll() }
                .accessibilityIdentifier("ai-history.dropAll")
                .accessibilityLabel("Drop all waiting changes in this turn")
                .disabled(turn.waiting.isEmpty)
            Button(undoTitle(turn)) { model.undoTurn() }
                .accessibilityIdentifier("ai-history.undoTurn")
                .accessibilityLabel("Undo the whole turn")
                .disabled(!turn.canUndo)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    private func undoTitle(_ turn: AgentTurn) -> String {
        let n = turn.paths.filter { p in turn.changes.contains { $0.path == p && $0.state == .kept } }.count
        return n > 1 ? "Undo all \(n) together" : "Undo turn"
    }

    // MARK: - Conflicts

    @ViewBuilder
    private func conflictsView(_ turn: AgentTurn) -> some View {
        ForEach(Array(model.conflicts.enumerated()), id: \.offset) { index, conflict in
            if conflict.turn == turn.id {
                VStack(alignment: .leading, spacing: 10) {
                    Text("You edited the same words in “\(AIHistoryModel.noteName(conflict.path))”")
                        .font(.system(size: 16, weight: .semibold))
                        .accessibilityIdentifier("ai-history.conflict.title.\(index)")
                    Text("Nothing was changed there. Choose which version stands.")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    ForEach(Array(conflict.differences.enumerated()), id: \.offset) { dIndex, diff in
                        HStack(alignment: .top, spacing: 16) {
                            passage(label: "Yours now", text: diff.current,
                                    key: "conflict-\(index)-\(dIndex)-current")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            passage(label: "The other version", text: diff.other,
                                    key: "conflict-\(index)-\(dIndex)-other")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    HStack(spacing: 10) {
                        Button("Keep mine") { model.settle(conflict, choice: .current) }
                            .accessibilityIdentifier("ai-history.conflict.keepMine.\(index)")
                            .accessibilityLabel("Keep my version in \(AIHistoryModel.noteName(conflict.path))")
                        Button("Use the other") { model.settle(conflict, choice: .other) }
                            .accessibilityIdentifier("ai-history.conflict.useOther.\(index)")
                            .accessibilityLabel("Use the other version in \(AIHistoryModel.noteName(conflict.path))")
                    }
                }
                .padding(16)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("ai-history.conflict.\(index)")
            }
        }
    }

    // MARK: - Notes and changes

    private func noteGroup(_ turn: AgentTurn, path: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(AIHistoryModel.noteName(path)) { model.openNote(at: path) }
                    .buttonStyle(.plain)
                    .font(.system(size: 16))
                    .accessibilityIdentifier("ai-history.note.\(AIHistoryModel.noteName(path))")
                    .accessibilityLabel("Open \(AIHistoryModel.noteName(path))")
                Spacer()
            }
            ForEach(turn.changes.filter { $0.path == path }) { change in
                changeRow(turn: turn, change: change)
                Divider()
            }
        }
    }

    private func changeRow(turn: AgentTurn, change: AgentChange) -> some View {
        let key = AIHistoryModel.changeKey(turn: turn.id, change: change)
        let note = AIHistoryModel.noteName(change.path)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(AIHistoryModel.stateText(change.state))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai-history.change.state.\(key)")
                Spacer()
                if change.state == .waiting {
                    Button("Keep") { model.keepChange(change.id) }
                        .accessibilityIdentifier("ai-history.change.keep.\(key)")
                        .accessibilityLabel("Keep this change in \(note)")
                    Button("Drop") { model.dropChange(change.id) }
                        .accessibilityIdentifier("ai-history.change.drop.\(key)")
                        .accessibilityLabel("Drop this change in \(note)")
                }
            }
            passage(label: "Old words", text: change.find, key: "\(key)-find")
            passage(label: "New words", text: change.replace, key: "\(key)-replace")
            if !change.why.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(change.why)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai-history.change.why.\(key)")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(model.selectedChangeKey == key ? Color.accentColor.opacity(0.12) : Color.clear)
        )
        .id(key)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedChangeKey = key }
        .accessibilityIdentifier("ai-history.change.\(key)")
    }

    private func passage(label: String, text: String, key: String) -> some View {
        let isExpanded = expanded.contains(key)
        let preview = AIHistoryModel.preview(text, expanded: isExpanded)
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(preview.text.isEmpty ? "(nothing)" : preview.text)
                .font(.system(size: 15))
                .textSelection(.enabled)
            if preview.truncated || (isExpanded && text.count > 240) {
                Button(isExpanded ? "Show less" : "Show all") {
                    if isExpanded { expanded.remove(key) } else { expanded.insert(key) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("ai-history.passage.toggle.\(key)")
                .accessibilityLabel(isExpanded ? "Show less of \(label.lowercased())" : "Show all of \(label.lowercased())")
            }
        }
    }
}
