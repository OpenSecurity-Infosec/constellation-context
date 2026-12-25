import AppKit
import ContextStore
import SwiftUI

/// The new words' colours, in both appearances. The green text reaches
/// 4.5:1 against its own light-green ground (see the contrast test).
enum AIHistoryColors {
    static let newText = NSColor(name: "AIHistoryNewText") { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
        return ContextTheme.hex(dark ? "A6E3A1" : "14532D")
    }
    static let newBackground = NSColor(name: "AIHistoryNewBackground") { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
        let base = ContextTheme.hex(dark ? "A6E3A1" : "7FB069")
        return base.withAlphaComponent(dark ? 0.18 : 0.32)
    }

    static func luminance(_ color: NSColor) -> Double {
        func lin(_ c: CGFloat) -> Double { c <= 0.03928 ? Double(c) / 12.92 : pow((Double(c) + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(color.redComponent) + 0.7152 * lin(color.greenComponent) + 0.0722 * lin(color.blueComponent)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let (hi, lo) = (luminance(a), luminance(b)) >= (luminance(b), luminance(a))
            ? (luminance(a), luminance(b)) : (luminance(b), luminance(a))
        return (hi + 0.05) / (lo + 0.05)
    }
}

/// "What the AIs changed": a list of entries at the left (time, AI
/// initial, what was asked, then the note or the count), and one entry
/// at the right — one line per change, old words struck through beside
/// the new words, quiet actions at the right. The view never touches
/// the disk; every button calls the model, which goes through
/// `Workspace.apply(.turn(…))`.
struct AIHistoryView: View {
    @Bindable var model: AIHistoryModel
    var onClose: () -> Void = { NSApp.keyWindow?.close() }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Pane: Hashable { case root, list, detail }

    @State private var expanded: Set<String> = []
    @FocusState private var pane: Pane?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's title bar already says "What the AIs changed".
            if !model.hasLoaded {
                Text("Loading…")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .accessibilityIdentifier("ai-history.loading")
            } else if model.isEmpty {
                Text("No AI changes yet.")
                    .font(.body)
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
        .onKeyPress(.upArrow) {
            guard pane != .detail else { return .ignored }
            model.moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard pane != .detail else { return .ignored }
            model.moveSelection(by: 1)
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
                        .font(.system(.largeTitle, design: .serif))
                        .foregroundStyle(.primary)
                        .padding(.top, 14)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.ctxPanelBackground)
        .frame(width: 500)
        .focusable()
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
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
                .accessibilityHidden(true)
            if row.isDamaged {
                Text("!")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.secondary.opacity(0.25)))
                    .accessibilityHidden(true)
            } else {
                Text(row.agentInitial)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(nsColor: ContextTheme.hex("12131E")))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color(nsColor: ContextTheme.hex(
                        AIHistoryModel.agentColourHex(row.agent ?? "")))))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.headline)
                    .font(.body)
                    .lineLimit(2)
                Text(row.subline)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 5)
        .listRowBackground(model.selectedID == row.id
            ? Color.secondary.opacity(0.14) : Color.clear)
        .listRowSeparator(.visible)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("ai-history.row.\(row.id)")
        .accessibilityLabel(row.accessibilityLabel)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if model.selectedIsDamaged {
            Text("This record can't be read, so there's nothing to press here.")
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("ai-history.damagedDetail")
        } else if model.selectedID == nil {
            Text("Select an entry.")
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("ai-history.noSelection")
        } else if let turn = model.selectedTurn {
            turnDetail(turn)
        } else {
            Text("Loading…")
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func turnDetail(_ turn: AgentTurn) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.selectedRow?.headline ?? "")
                    .font(.system(.title2, design: .serif))
                    .accessibilityIdentifier("ai-history.detail.title")
                    .accessibilityAddTraits(.isHeader)
                if let asked = AIHistoryModel.askedLine(turn) {
                    Text(asked)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("ai-history.detail.asked")
                }
                Text(model.selectedRow?.detailSubline ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        detailRows(turn)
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
                    model.keepSelectedChange()
                    return .handled
                }
                .onKeyPress(.delete) {
                    model.dropSelectedChange()
                    return .handled
                }
                .onKeyPress(keys: [KeyEquivalent("z")]) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    model.undoSelectedNote()
                    return .handled
                }
                .onChange(of: model.selectedChangeKey) { _, key in
                    guard let key else { return }
                    if reduceMotion {
                        proxy.scrollTo(key, anchor: .center)
                    } else {
                        withAnimation { proxy.scrollTo(key, anchor: .center) }
                    }
                }
            }
            .accessibilityIdentifier("ai-history.detail")

            if let status = model.status {
                Divider()
                Text(status)
                    .font(.caption)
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

    @ViewBuilder
    private func detailRows(_ turn: AgentTurn) -> some View {
        conflictsView(turn)
        ForEach(Array(turn.changes.enumerated()), id: \.element.id) { index, change in
            let previousPath = index > 0 ? turn.changes[index - 1].path : nil
            let pathIndex = turn.paths.firstIndex(of: change.path) ?? 0
            changeRow(turn: turn, change: change, path: change.path,
                      pathIndex: pathIndex, isFirstInNote: previousPath != change.path,
                      globalIndex: index)
        }
        if turn.canUndo {
            let keptNotes = keptNoteCount(turn)
            Button(keptNotes > 1 ? "Undo all \(keptNotes) together" : "Undo") { model.undoTurn() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("ai-history.undoTurn")
                .accessibilityLabel("Undo all saved changes")
                .disabled(model.isBusy)
        }
    }

    private func actionBar(_ turn: AgentTurn) -> some View {
        let waiting = turn.waiting.count
        return HStack(spacing: 10) {
            Button(waiting == 1 ? "Keep" : "Keep all \(waiting)") { model.keepAll() }
                .accessibilityIdentifier("ai-history.keepAll")
                .accessibilityLabel("Keep all waiting changes")
                .disabled(model.isBusy || waiting == 0)
            Button(waiting == 1 ? "Drop" : "Drop all \(waiting)") { model.dropAll() }
                .accessibilityIdentifier("ai-history.dropAll")
                .accessibilityLabel("Drop all waiting changes")
                .disabled(model.isBusy || waiting == 0)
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
                let passages = model.conflictPassages(for: conflict)
                let isPrivate = passages.isEmpty && model.isPrivateNote(conflict.path)
                let decideAll = conflict.differences.count > 1
                VStack(alignment: .leading, spacing: 10) {
                    Text(isPrivate ? "A private note" : AIHistoryModel.conflictTitle(conflict))
                        .font(.headline)
                        .accessibilityIdentifier("ai-history.conflict.title.\(index)")
                    Text(isPrivate
                        ? "Nothing was changed there. \(conflict.differences.count) \(conflict.differences.count == 1 ? "difference" : "differences") to choose between, in words that stay private."
                        : (decideAll
                            ? "Nothing was changed there. Choosing decides every difference in this note."
                            : "Nothing was changed there. Choose which version stands."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(Array(passages.enumerated()), id: \.offset) { dIndex, pair in
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Yours now")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(pair.current.isEmpty ? "—" : pair.current)
                                    .font(.body)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Yours now: \(pair.current)")
                            .accessibilityIdentifier("ai-history.conflict.\(index).current.\(dIndex)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("The other version")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(pair.other.isEmpty ? "—" : pair.other)
                                    .font(.body)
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
                                ? "Keep my version for the whole note \(isPrivate ? "a private note" : AIHistoryModel.noteName(conflict.path))"
                                : "Keep my version in \(isPrivate ? "a private note" : AIHistoryModel.noteName(conflict.path))")
                            .disabled(model.isBusy)
                        Button("Use the other") { model.settle(conflict, choice: .other) }
                            .accessibilityIdentifier("ai-history.conflict.useOther.\(index)")
                            .accessibilityLabel(decideAll
                                ? "Use the other version for the whole note \(isPrivate ? "a private note" : AIHistoryModel.noteName(conflict.path))"
                                : "Use the other version in \(isPrivate ? "a private note" : AIHistoryModel.noteName(conflict.path))")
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
        let display = model.display(for: change, in: turn)
        return HStack(alignment: .top, spacing: 12) {
            noteColumn(turn: turn, change: change, path: path, pathIndex: pathIndex,
                       isFirstInNote: isFirstInNote, display: display)
            changeBody(turn: turn, change: change, path: path, key: key,
                       display: display, globalIndex: globalIndex)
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

    @ViewBuilder
    private func noteColumn(turn: AgentTurn, change: AgentChange, path: String, pathIndex: Int,
                            isFirstInNote: Bool, display: AIHistoryModel.ChangeDisplay) -> some View {
        Group {
            if display.isPrivate {
                Text(display.privacyText)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai-history.private.\(pathIndex)")
            } else if isFirstInNote {
                let note = AIHistoryModel.noteName(change.path)
                Button(AIHistoryModel.sanitized(note, limit: 120)) { model.openNote(at: path) }
                    .buttonStyle(.plain)
                    .font(.body)
                    .accessibilityIdentifier("ai-history.note.\(pathIndex)")
                    .accessibilityLabel("Open \(note)")
            } else {
                Text("")
            }
        }
        .frame(width: 170, alignment: .leading)
    }

    @ViewBuilder
    private func changeBody(turn: AgentTurn, change: AgentChange, path: String, key: String,
                            display: AIHistoryModel.ChangeDisplay, globalIndex: Int) -> some View {
        let note = AIHistoryModel.noteName(change.path)
        let isExpanded = expanded.contains(key)
        VStack(alignment: .leading, spacing: 3) {
            if display.isPrivate {
                privateBody(turn: turn, change: change, path: path, display: display, globalIndex: globalIndex)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    inlineDiff(old: isExpanded ? display.oldFull : display.oldCut,
                               new: isExpanded ? display.newFull : display.newCut)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions(turn: turn, change: change, note: note, index: globalIndex)
                }
                let reason = AIHistoryModel.sanitized(change.why)
                if !reason.isEmpty {
                    Text(reason)
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("ai-history.change.why.\(globalIndex)")
                }
                if display.truncated && !isExpanded {
                    HStack(spacing: 8) {
                        Text(AIHistoryModel.charactersShownText(shown: display.shown, total: display.total))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("ai-history.change.count.\(globalIndex)")
                        Button("Show all") { expanded.insert(key) }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityIdentifier("ai-history.change.toggle.\(globalIndex)")
                            .accessibilityLabel("Show all of this change")
                    }
                } else if isExpanded && display.truncated {
                    Button("Show less") { expanded.remove(key) }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("ai-history.change.toggle.\(globalIndex)")
                        .accessibilityLabel("Show less of this change")
                }
            }
        }
    }

    @ViewBuilder
    private func privateBody(turn: AgentTurn, change: AgentChange, path: String,
                             display: AIHistoryModel.ChangeDisplay, globalIndex: Int) -> some View {
        let count = turn.changes.count { $0.path == path }
        let word = count == 1 ? "change" : "changes"
        HStack(alignment: .top, spacing: 8) {
            Text("\(display.privacyText) \u{00b7} \(count) \(word)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ai-history.change.private.\(globalIndex)")
            actions(turn: turn, change: change, note: display.privacyText, index: globalIndex)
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
            Button(AIHistoryModel.undoNoteTitle(turn: turn, path: change.path)) { model.undoNote(change.path) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("ai-history.change.undo.\(index)")
                .accessibilityLabel("Undo the saved changes in \(note)")
                .disabled(model.isBusy)
        } else {
            Text(AIHistoryModel.stateText(change.state))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Old words struck through and grey, then the new words in green —
    /// set apart visually from the window's own text.
    private func inlineDiff(old: String, new: String) -> some View {
        let ns = NSMutableAttributedString()
        if !old.isEmpty {
            ns.append(NSAttributedString(string: old, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            ]))
        }
        if !old.isEmpty, !new.isEmpty {
            ns.append(NSAttributedString(string: " "))
        }
        if !new.isEmpty {
            ns.append(NSAttributedString(string: new, attributes: [
                .foregroundColor: AIHistoryColors.newText,
                .backgroundColor: AIHistoryColors.newBackground,
            ]))
        }
        if old.isEmpty, new.isEmpty {
            ns.append(NSAttributedString(string: "(nothing)", attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        let attributed = AttributedString(ns)
        return Text(attributed)
            .font(.body)
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Old words: \(old.isEmpty ? "nothing" : old). New words: \(new.isEmpty ? "nothing" : new)")
    }
}
