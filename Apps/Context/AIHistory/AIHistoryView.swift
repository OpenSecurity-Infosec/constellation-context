import ContextStore
import SwiftUI

/// "What the AIs changed": a list of entries at the left (time, AI
/// initial, what was asked, then the note or the count), and one entry
/// at the right — one line per change, old words struck through beside
/// the new words, quiet actions at the right. The view never touches
/// the disk; every button calls the model, which goes through
/// `Workspace.apply(.turn(…))`.
struct AIHistoryView: View {
    @Bindable var model: AIHistoryModel
    var onClose: () -> Void = { NSApp.keyWindow?.close() }

    enum Pane: Hashable { case root, list, detail }

    @State private var expanded: Set<String> = []
    @FocusState private var pane: Pane?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's title bar already says "What the AIs changed".
            if !model.hasLoaded {
                Text("Loading…")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .accessibilityIdentifier("ai-history.loading")
            } else if model.isEmpty {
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
        .background(Color.ctxPanelBackground)
        .frame(minWidth: 900, minHeight: 520)
        .focusable()
        .focused($pane, equals: .root)
        .onAppear {
            pane = model.hasLoaded ? .list : .root
            if model.selectedID != nil { pane = .list }
        }
        .onChange(of: model.hasLoaded) { _, loaded in
            if loaded, !model.isEmpty, pane == .root || pane == nil { pane = .list }
        }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
        .accessibilityElement(children: .contain)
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
                        .font(.system(size: 30, design: .serif))
                        .foregroundStyle(.primary)
                        .padding(.top, 14)
                }
            }
        }
        .listStyle(.plain)
        .frame(width: 360)
        .focusable()
        .focused($pane, equals: .list)
        .onKeyPress(.rightArrow) {
            pane = .detail
            return .handled
        }
        .onKeyPress(.tab) {
            pane = .detail
            return .handled
        }
        .accessibilityIdentifier("ai-history.list")
    }

    private func rowView(_ row: AIHistoryModel.Row) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(row.started.map { AIHistoryModel.timeText($0) } ?? "")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
                .accessibilityHidden(true)
            if row.isDamaged {
                Text("!")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.secondary.opacity(0.25)))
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
        .padding(.vertical, 5)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("ai-history.row.\(row.id)")
        .accessibilityLabel(row.accessibilityLabel)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if model.selectedIsDamaged {
            Text("This record can't be read, so there's nothing to press here.")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("ai-history.damagedDetail")
        } else if model.selectedID == nil {
            Text("Select an entry.")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("ai-history.noSelection")
        } else if let turn = model.selectedTurn {
            turnDetail(turn)
        } else {
            Text("Loading…")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func turnDetail(_ turn: AgentTurn) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.selectedRow?.headline ?? "")
                    .font(.system(size: 22, design: .serif))
                    .accessibilityIdentifier("ai-history.detail.title")
                    .accessibilityAddTraits(.isHeader)
                if let asked = turn.asked {
                    let clean = AIHistoryModel.sanitized(asked)
                    if !clean.isEmpty {
                        Text("Asked: \(clean)")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(model.selectedRow?.detailSubline ?? "")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        conflictsView(turn)
                        ForEach(Array(turn.paths.enumerated()), id: \.offset) { pathIndex, path in
                            let changes = turn.changes.filter { $0.path == path }
                            ForEach(Array(changes.enumerated()), id: \.element.id) { changeIndex, change in
                                changeRow(turn: turn, change: change, path: path,
                                          pathIndex: pathIndex, isFirstInNote: changeIndex == 0,
                                          globalIndex: turn.changes.firstIndex(where: { $0.id == change.id }) ?? changeIndex)
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .focusable()
                .focused($pane, equals: .detail)
                .onKeyPress(.downArrow) { model.moveChange(by: 1); return .handled }
                .onKeyPress(.upArrow) { model.moveChange(by: -1); return .handled }
                .onKeyPress(.leftArrow) { pane = .list; return .handled }
                .onKeyPress(.return) {
                    model.openSelectedChange()
                    return .handled
                }
                .onChange(of: model.selectedChangeKey) { _, key in
                    guard let key else { return }
                    withAnimation { proxy.scrollTo(key, anchor: .center) }
                }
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
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status)
                    .accessibilityIdentifier("ai-history.status")
            }

            Divider()
            actionBar(turn)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }

    private func actionBar(_ turn: AgentTurn) -> some View {
        let waiting = turn.waiting.count
        let keptNotes = keptNoteCount(turn)
        return HStack(spacing: 10) {
            Button(waiting == 1 ? "Keep" : "Keep all \(waiting)") { model.keepAll() }
                .accessibilityIdentifier("ai-history.keepAll")
                .accessibilityLabel("Keep all waiting changes")
                .disabled(model.isBusy || waiting == 0)
            Button(waiting == 1 ? "Drop" : "Drop all \(waiting)") { model.dropAll() }
                .accessibilityIdentifier("ai-history.dropAll")
                .accessibilityLabel("Drop all waiting changes")
                .disabled(model.isBusy || waiting == 0)
            Button(keptNotes > 1 ? "Undo all \(keptNotes) together" : "Undo") { model.undoTurn() }
                .accessibilityIdentifier("ai-history.undoTurn")
                .accessibilityLabel("Undo all saved changes")
                .disabled(model.isBusy || !turn.canUndo)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    private func keptNoteCount(_ turn: AgentTurn) -> Int {
        turn.paths.filter { p in turn.changes.contains { $0.path == p && $0.state == .kept } }.count
    }

    // MARK: - Conflicts

    @ViewBuilder
    private func conflictsView(_ turn: AgentTurn) -> some View {
        ForEach(Array(model.conflicts.enumerated()), id: \.offset) { index, conflict in
            if conflict.turn == turn.id {
                let passages = AIHistoryModel.conflictPassages(conflict)
                let decideAll = conflict.differences.count > 1
                VStack(alignment: .leading, spacing: 10) {
                    Text("You edited the same words in “\(AIHistoryModel.sanitized(AIHistoryModel.noteName(conflict.path)))”")
                        .font(.system(size: 16, weight: .semibold))
                        .accessibilityIdentifier("ai-history.conflict.title.\(index)")
                    Text(decideAll
                        ? "Nothing was changed there. Choosing decides every difference in this note."
                        : "Nothing was changed there. Choose which version stands.")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    ForEach(Array(passages.enumerated()), id: \.offset) { dIndex, pair in
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Yours now")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Text(pair.current.isEmpty ? "—" : pair.current)
                                    .font(.system(size: 15))
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Yours now: \(pair.current)")
                            .accessibilityIdentifier("ai-history.conflict.\(index).current.\(dIndex)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("The other version")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Text(pair.other.isEmpty ? "—" : pair.other)
                                    .font(.system(size: 15))
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("The other version: \(pair.other)")
                            .accessibilityIdentifier("ai-history.conflict.\(index).other.\(dIndex)")
                        }
                    }
                    HStack(spacing: 10) {
                        Button("Keep mine") { model.settle(conflict, choice: .current) }
                            .accessibilityIdentifier("ai-history.conflict.keepMine.\(index)")
                            .accessibilityLabel(decideAll
                                ? "Keep my version for the whole note \(AIHistoryModel.noteName(conflict.path))"
                                : "Keep my version in \(AIHistoryModel.noteName(conflict.path))")
                            .disabled(model.isBusy)
                        Button("Use the other") { model.settle(conflict, choice: .other) }
                            .accessibilityIdentifier("ai-history.conflict.useOther.\(index)")
                            .accessibilityLabel(decideAll
                                ? "Use the other version for the whole note \(AIHistoryModel.noteName(conflict.path))"
                                : "Use the other version in \(AIHistoryModel.noteName(conflict.path))")
                            .disabled(model.isBusy)
                    }
                }
                .padding(16)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ai-history.conflict.\(index)")
            }
        }
    }

    // MARK: - Notes and changes, one line per change

    private func changeRow(turn: AgentTurn, change: AgentChange, path: String, pathIndex: Int, isFirstInNote: Bool, globalIndex: Int) -> some View {
        let key = AIHistoryModel.changeKey(turn: turn.id, change: change)
        let note = AIHistoryModel.noteName(change.path)
        let isExpanded = expanded.contains(key)
        let diff = AIHistoryModel.diffPreview(old: change.find, new: change.replace, expanded: isExpanded)
        return HStack(alignment: .top, spacing: 12) {
            Group {
                if isFirstInNote {
                    Button(AIHistoryModel.sanitized(note, limit: 120)) { model.openNote(at: path) }
                        .buttonStyle(.plain)
                        .font(.system(size: 16))
                        .accessibilityIdentifier("ai-history.note.\(pathIndex)")
                        .accessibilityLabel("Open \(note)")
                } else {
                    Text("")
                }
            }
            .frame(width: 170, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 8) {
                inlineDiff(old: diff.old, new: diff.new)
                    .frame(maxWidth: .infinity, alignment: .leading)
                actions(turn: turn, change: change, note: note, index: globalIndex)
            }
            let reason = AIHistoryModel.sanitized(change.why)
            if !reason.isEmpty {
                Text(reason)
                    .font(.system(size: 14).italic())
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai-history.change.why.\(globalIndex)")
            }
            if diff.truncated || (isExpanded && (change.find.count > 140 || change.replace.count > 140)) {
                Button(isExpanded ? "Show less" : "Show all") {
                    if isExpanded { expanded.remove(key) } else { expanded.insert(key) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("ai-history.change.toggle.\(globalIndex)")
                .accessibilityLabel(isExpanded ? "Show less of this change" : "Show all of this change")
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(model.selectedChangeKey == key ? Color.accentColor.opacity(0.12) : Color.clear)
        )
        .id(key)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedChangeKey = key }
        .onAppear { model.buildCounter.value += 1 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-history.change.\(globalIndex)")
        }
    }

    @ViewBuilder
    private func actions(turn: AgentTurn, change: AgentChange, note: String, index: Int) -> some View {
        if change.state == .waiting {
            HStack(spacing: 8) {
                Button("Keep") { model.keepChange(change.id) }
                    .accessibilityIdentifier("ai-history.change.keep.\(index)")
                    .accessibilityLabel("Keep this change in \(note)")
                    .disabled(model.isBusy)
                Button("Drop") { model.dropChange(change.id) }
                    .accessibilityIdentifier("ai-history.change.drop.\(index)")
                    .accessibilityLabel("Drop this change in \(note)")
                    .disabled(model.isBusy)
            }
        } else if change.state == .kept, turn.canUndo {
            Button("Undo") { model.undoNote(change.path) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("ai-history.change.undo.\(index)")
                .accessibilityLabel("Undo the saved changes in \(note)")
                .disabled(model.isBusy)
        } else {
            Text(AIHistoryModel.stateText(change.state))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    /// Old words struck through and grey, then the new words in green —
    /// set apart visually from the window's own text.
    private func inlineDiff(old: String, new: String) -> some View {
        let text: Text = {
            var result = Text("")
            if !old.isEmpty {
                result = result + Text(verbatim: old).strikethrough().foregroundColor(.secondary)
            }
            if !old.isEmpty, !new.isEmpty {
                result = result + Text(verbatim: " ")
            }
            if !new.isEmpty {
                result = result + Text(verbatim: new).foregroundColor(Color(nsColor: .systemGreen))
            }
            if old.isEmpty, new.isEmpty {
                result = Text(verbatim: "(nothing)").foregroundColor(.secondary)
            }
            return result
        }()
        return text
            .font(.system(size: 15))
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Old words: \(old.isEmpty ? "nothing" : old). New words: \(new.isEmpty ? "nothing" : new)")
    }
}
