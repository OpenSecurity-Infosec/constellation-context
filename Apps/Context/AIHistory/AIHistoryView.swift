import AppKit
import ContextStore
import SwiftUI

/// New words: green on a light green ground, readable on both appearances.
enum AIHistoryColors {
    static let newText = dynamic(light: "14532D", dark: "A6E3A1")
    static let newBackground = dynamic(light: "7FB069", dark: "A6E3A1", alpha: (0.32, 0.18))

    /// One colour per AI, picked by its name so it stays the same.
    static func agent(_ name: String) -> Color {
        let palette = ["F9D698", "8FB8FF", "A6E3A1", "FAB387", "F38BA8", "B4BEFE", "94E2D5"]
        let sum = name.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value }
        return Color(nsColor: ContextTheme.hex(palette[Int(sum % UInt32(palette.count))]))
    }

    private static func dynamic(light: String, dark: String, alpha: (light: CGFloat, dark: CGFloat) = (1, 1)) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? ContextTheme.hex(dark).withAlphaComponent(alpha.dark) : ContextTheme.hex(light).withAlphaComponent(alpha.light)
        }
    }
}

/// The entries at the left, the chosen one at the right: a line per change,
/// old words struck through before the new ones. Shows what the model holds
/// and works nothing out itself.
struct AIHistoryView: View {
    let model: AIHistoryModel
    var onClose: () -> Void = {}

    private enum Pane: Hashable { case list, detail }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Set<Int> = []
    @FocusState private var pane: Pane?

    var body: some View {
        Group {
            if !model.hasLoaded {
                centered("Loading…", id: "ai-history.loading")
            } else if model.isEmpty {
                centered("No AI changes yet.", id: "ai-history.empty")
            } else {
                GeometryReader { space in
                    HStack(spacing: 0) {
                        list.frame(width: min(560, max(340, space.size.width * 0.44)))
                        Divider()
                        VStack(alignment: .leading, spacing: 0) {
                            detail
                            statusLine
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(minWidth: 900, minHeight: 520)
        .background(Color.ctxPanelBackground)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.escape) { onClose(); return .handled }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard pane != .detail else { return .ignored }
            model.moveSelection(by: press.key == .upArrow ? -1 : 1)
            return .handled
        }
        .onAppear { pane = .list }
        .onChange(of: model.hasLoaded) { _, loaded in if loaded { pane = .list } }
        .onChange(of: model.detail?.id) { expanded = [] }
    }

    private func centered(_ text: String, id: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier(id)
    }

    // MARK: - The list

    private var list: some View {
        ScrollViewReader { proxy in
            List(selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.rows) { row($0) }
                    } header: {
                        Text(section.title)
                            .font(.system(.largeTitle, design: .serif))
                            .foregroundStyle(.primary)
                            .padding(.top, 14)
                            .padding(.leading, 10)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .focusable()
            .focused($pane, equals: .list)
            .focusEffectDisabled()
            .onKeyPress(keys: [.rightArrow, .tab]) { press in
                guard !press.modifiers.contains(.shift) else { return .ignored }
                pane = .detail
                return .handled
            }
            .onChange(of: model.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .accessibilityIdentifier("ai-history.list")
    }

    private func row(_ row: AIHistoryRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.time)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(minWidth: 62, alignment: .leading)
            Text(row.initial)
                .font(.caption.weight(.semibold))
                .foregroundStyle(row.isDamaged ? Color.primary : Color(nsColor: ContextTheme.hex("12131E")))
                .frame(width: 20, height: 20)
                .background(Circle().fill(row.isDamaged ? Color.secondary.opacity(0.25) : AIHistoryColors.agent(row.agent)))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.title3)
                Text(row.subline)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .opacity(model.isChecking ? 0 : 1)
            }
            .lineLimit(2)
        }
        .padding(.vertical, 6)
        .padding(.leading, 10)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 10).fill(model.selectedID == row.id ? Color.secondary.opacity(0.18) : .clear)
        )
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isChecking ? row.title : row.spoken)
        .accessibilityIdentifier("ai-history.row.\(row.id)")
    }

    // MARK: - One entry

    @ViewBuilder
    private var detail: some View {
        if let detail = model.detail {
            if detail.isDamaged {
                note("This record can't be read, so nothing in it can be kept or undone.", id: "ai-history.damaged")
            } else {
                entry(detail).opacity(model.isChecking ? 0 : 1)
            }
        } else {
            note(model.selectedID == nil ? "Select an entry." : "Loading…", id: "ai-history.none")
        }
    }

    private func note(_ text: String, id: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status = model.status {
            Divider()
            Text(status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .accessibilityIdentifier("ai-history.status")
        }
    }

    private func entry(_ detail: AIHistoryDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(detail.title)
                    .font(.system(.title, design: .serif))
                    .foregroundStyle(Color.primary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("ai-history.title")
                if let asked = detail.asked { Text(asked).accessibilityIdentifier("ai-history.asked") }
                if let says = detail.says { Text(says).accessibilityIdentifier("ai-history.says") }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.panels.filter { $0.conflict.turn == detail.id }) { panel($0).padding(.bottom, 14) }
                        ForEach(detail.changes) { change($0, in: detail) }
                        if detail.keptPaths.count > 1 {
                            Divider()
                            Button(detail.undoAllTitle) { model.undoAll() }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isBusy)
                                .padding(.vertical, 14)
                                .accessibilityIdentifier("ai-history.undoAll")
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .focusable()
                .focused($pane, equals: .detail)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    model.moveChange(by: press.key == .upArrow ? -1 : 1)
                    return .handled
                }
                .onKeyPress(.leftArrow) { pane = .list; return .handled }
                .onKeyPress(.return) { model.keepSelected(); return .handled }
                // The key sends U+007F, which `.delete` does not match.
                .onKeyPress(keys: [.delete, "\u{7F}"]) { _ in model.dropSelected(); return .handled }
                .onChange(of: model.selectedChange) { _, change in
                    guard let change else { return }
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(change, anchor: .center) }
                }
            }
            .id(detail.id)

            if !detail.waiting.isEmpty {
                let count = detail.waiting.count
                Divider()
                HStack(spacing: 10) {
                    Button(count == 1 ? "Keep" : "Keep all \(count)") { model.keepAll() }
                        .accessibilityIdentifier("ai-history.keepAll")
                    Button(count == 1 ? "Drop" : "Drop all \(count)") { model.dropAll() }
                        .accessibilityIdentifier("ai-history.dropAll")
                }
                .disabled(model.isBusy)
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
            }
        }
    }

    // MARK: - One change

    private func change(_ change: AIHistoryChange, in detail: AIHistoryDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                noteName(change).frame(width: 150, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    if change.sight == .open {
                        words(change)
                    } else {
                        Text("Its words are not shown.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                actions(change, in: detail)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(model.selectedChange == change.id ? Color.accentColor.opacity(0.14) : .clear))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedChange = change.id
            pane = .detail
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(model.selectedChange == change.id ? .isSelected : [])
        .accessibilityIdentifier("ai-history.change.\(change.id)")
    }

    @ViewBuilder
    private func noteName(_ change: AIHistoryChange) -> some View {
        if !change.isFirst {
            Color.clear.frame(height: 1)
        } else if change.sight == .open {
            Button(change.note) { model.open(change) }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(change.note)")
        } else {
            Text(change.note).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func words(_ change: AIHistoryChange) -> some View {
        let words = change.words, isWhole = expanded.contains(change.id)
        let old = isWhole ? words.old : words.oldStart, new = isWhole ? words.new : words.newStart
        Text(Self.inline(old: old, new: new))
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Old words: \(old.isEmpty ? "none" : old). New words: \(new.isEmpty ? "none" : new).")
            .accessibilityIdentifier("ai-history.words.\(change.id)")
        if let hint = words.hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
        if !change.reason.isEmpty { Text(change.reason).font(.callout.italic()).foregroundStyle(.secondary) }
        if words.isCut {
            HStack(spacing: 8) {
                if !isWhole {
                    Text("\(words.shown.formatted()) of \(words.total.formatted()) characters shown").foregroundStyle(.secondary)
                }
                Button(isWhole ? "Show less" : "Show all") { expanded.formSymmetricDifference([change.id]) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private func actions(_ change: AIHistoryChange, in detail: AIHistoryDetail) -> some View {
        if change.state == .waiting {
            HStack(spacing: 8) {
                Button("Keep") { model.keep(change.id) }.accessibilityLabel("Keep this change in \(change.note)")
                Button("Drop") { model.drop(change.id) }.accessibilityLabel("Drop this change in \(change.note)")
            }
            .disabled(model.isBusy)
        } else if change.isFirstKept {
            // One per note, because it takes back all that was kept there.
            let title = detail.undoNoteTitle(change.path)
            Button(title) { model.undoNote(change.path) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .disabled(model.isBusy)
                .frame(maxWidth: 130, alignment: .trailing)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("\(title) in \(change.note)")
                .accessibilityIdentifier("ai-history.undo.\(change.id)")
        } else {
            Text(AIHistoryReader.stateText([change.state])).font(.callout).foregroundStyle(.secondary)
        }
    }

    static func inline(old: String, new: String) -> AttributedString {
        var before = AttributedString(old), after = AttributedString(new)
        before.strikethroughStyle = .single
        before.foregroundColor = .secondary
        after.foregroundColor = Color(nsColor: AIHistoryColors.newText)
        after.backgroundColor = Color(nsColor: AIHistoryColors.newBackground)
        return old.isEmpty || new.isEmpty ? before + after : before + AttributedString(" ") + after
    }

    // MARK: - A conflict

    private func panel(_ panel: AIHistoryPanel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if panel.sight == .gone {
                Text("This note is gone.").font(.headline)
                Button("Close") { model.dismiss(panel) }.accessibilityLabel("Close: this note is gone")
            } else {
                Text(panel.note).foregroundStyle(.secondary)
                Text("You and the AI changed this passage.").font(.headline)
                Text(panel.explanation).font(.callout).foregroundStyle(.secondary)
                if panel.passages.isEmpty { Text("Its words are not shown.").foregroundStyle(.secondary) }
                ForEach(Array(panel.passages.enumerated()), id: \.offset) { index, passage in
                    HStack(alignment: .top, spacing: 16) {
                        side("Yours now", passage.current, id: "\(panel.id).yours.\(index)")
                        side("The other version", passage.other, id: "\(panel.id).other.\(index)")
                    }
                    if let hint = passage.hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
                }
                HStack(spacing: 10) {
                    Button("Keep mine") { model.settle(panel, .current) }.accessibilityLabel("Keep mine in \(panel.note)")
                    Button("Use the other") { model.settle(panel, .other) }.accessibilityLabel("Use the other in \(panel.note)")
                }
                .accessibilityHint(panel.explanation)
                .disabled(model.isBusy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-history.panel.\(panel.id)")
    }

    private func side(_ title: String, _ text: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(verbatim: text.isEmpty ? "(nothing)" : text).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(text.isEmpty ? "nothing" : text)")
        .accessibilityIdentifier("ai-history.\(id)")
    }
}
