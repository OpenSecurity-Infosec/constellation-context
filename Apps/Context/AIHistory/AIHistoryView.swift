import AppKit
import ContextDomain
import ContextStore
import SwiftUI

/// One colour per AI, from the theme and picked by its name so it stays the same.
enum AIHistoryColors {
    static let palette: [ThemeToken] = [.accent, .warn, .good, .live, .bad, .strategy]

    /// The ones most people have, so that no two of them look the same.
    private static let known: [String: ThemeToken] = ["servitor": .accent, "claude-code": .warn, "local-model": .good]

    /// "Claude Code" and "claude-code" are the same AI.
    static func agent(_ name: String) -> Color { .ctx(token(name)) }

    static func token(_ name: String) -> ThemeToken {
        let name = String(name.lowercased().map { $0 == " " || $0 == "_" ? "-" : $0 })
        if let token = known[name] { return token }
        let sum = name.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value }
        return palette[Int(sum % UInt32(palette.count))]
    }
}

/// The entries at the left, the chosen one at the right: a line per change,
/// old words struck through before the new ones. Shows what the model holds
/// and works nothing out itself.
struct AIHistoryView: View {
    let model: AIHistoryModel
    var onClose: () -> Void = {}

    private enum Pane: Hashable { case list, detail, slider }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Set<Int> = []
    @State private var listHeight: CGFloat = 0
    @State private var isOverGoBack = false
    @FocusState private var pane: Pane?
    @FocusState private var isOnGoBack: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.ctx(.window).ignoresSafeArea()
            Group {
                if !model.hasLoaded {
                    centered("Loading…", id: "ai-history.loading")
                } else if model.isEmpty {
                    centered("No AI changes yet.", id: "ai-history.empty")
                } else {
                    CtxTwoColumnPage(leftInset: 82, rightInset: 35, lineTop: 48) {
                        listKeys(leftColumn)
                    } right: {
                        rightColumn
                    }
                }
            }
            Text("What the AIs changed")
                .font(.system(size: 13))
                .foregroundStyle(Color.ctx(.tertiary))
                .frame(height: 20)
                .padding(.top, 12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .frame(minWidth: 900, minHeight: 520)
        .background { listKeys(keys(.list)) }
        .onKeyPress(.escape) { onClose(); return .handled }
        .onAppear { pane = .list }
        .onChange(of: model.hasLoaded) { _, loaded in if loaded { pane = .list } }
        .onChange(of: model.detail?.id) { expanded = [] }
    }

    /// Holds the keyboard for a pane. It lies behind the pane, not around it:
    /// everything inside a focused view counts as focused, so all the buttons
    /// in the pane would draw their focus ring at once.
    private func keys(_ pane: Pane) -> some View {
        Color.clear
            .focusable()
            .focused($pane, equals: pane)
            .focusEffectDisabled()
            .accessibilityHidden(true)
    }

    /// The list's own keys. Not around the page: Tab on a button at the right
    /// would go back to the changes, and never reach the next button.
    private func listKeys(_ content: some View) -> some View {
        content
            .onKeyPress(keys: [.rightArrow, .tab]) { press in
                guard pane != .slider, !press.modifiers.contains(.shift) else { return .ignored }
                pane = .detail
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard pane != .slider else { return .ignored }
                model.moveSelection(by: press.key == .upArrow ? -1 : 1)
                return .handled
            }
    }

    private func centered(_ text: String, id: String) -> some View {
        Text(text)
            .foregroundStyle(Color.ctx(.secondary))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier(id)
    }

    // MARK: - The list

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A plain stack in a plain scroll view: no focus of its own, no
            // negative padding, no hidden background. Rows are a fixed 68 high.
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.sections) { section in
                            Text(section.title)
                                .font(.system(size: 30, design: .serif))
                                .foregroundStyle(Color.ctx(.text))
                                .frame(height: 40, alignment: .leading)
                                .offset(y: -3) // the serif sits lower in its line than the board's
                                .padding(.bottom, 4)
                                .padding(.leading, 14)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(section.rows) { row($0).id($0.id) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.top, 84)
                    .padding(.bottom, 12)
                }
                .onChange(of: model.selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .accessibilityIdentifier("ai-history.list")
            // The cards reach 14 points left of the text; the slider lines up with the text.
            slider.frame(width: 508).padding(.leading, 14).padding(.top, 8).padding(.bottom, 40)
        }
        .frame(width: 520, alignment: .leading)
    }

    private func row(_ row: AIHistoryRow) -> some View {
        let isChosen = model.selectedID == row.id
        return Button { model.select(row.id) } label: {
            HStack(alignment: .top, spacing: 0) {
                Text(row.time)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ctx(.secondary))
                    .frame(width: 80, height: 22, alignment: .leading)
                    .padding(.top, 1)
                Text(row.initial)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.ctx(.deep))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(row.isDamaged ? Color.ctx(.faint) : AIHistoryColors.agent(row.agent)))
                    .padding(.top, 2)
                    .padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.ctx(.text))
                        .lineLimit(1)
                        .frame(height: 24, alignment: .leading)
                    Text(row.subline)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.ctx(.secondary))
                        .lineLimit(1)
                        .frame(height: 20, alignment: .leading)
                        .opacity(model.isChecking ? 0 : 1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 9)
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isChosen ? Color.ctx(.selected) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .ctxFocusRing(radius: 10)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isChecking ? row.title : row.spoken)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("ai-history.row.\(row.id)")
    }

    // MARK: - The time slider

    @ViewBuilder
    private var slider: some View {
        if let range = model.sliderRange, let time = model.goBackTime {
            let span = range.upperBound.timeIntervalSince(range.lowerBound)
            let fraction = span > 0 ? min(max(time.timeIntervalSince(range.lowerBound) / span, 0), 1) : 0
            VStack(spacing: 3) {
                GeometryReader { space in
                    let width = space.size.width, knob: CGFloat = 15
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.ctx(.selected)).frame(height: 3)
                        RoundedRectangle(cornerRadius: 2).fill(Color.ctx(.accent)).frame(width: width * fraction, height: 3)
                        Circle().fill(Color.ctx(.text)).frame(width: knob, height: knob)
                            .offset(x: width * fraction - knob / 2 - (fraction == 1 ? 1 : 0))
                            .ctxFocusRing(radius: knob / 2)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        let x = min(max(drag.location.x / max(width, 1), 0), 1)
                        model.pickTime(range.lowerBound.addingTimeInterval(span * x))
                    })
                }
                .frame(height: 22)
                .focusable()
                .focused($pane, equals: .slider)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    model.pickTime(time.addingTimeInterval(press.key == .leftArrow ? -900 : 900))
                    return .handled
                }
                .accessibilityElement()
                .accessibilityLabel("Go back to")
                .accessibilityValue(AIHistoryGoBack.spoken(time))
                .accessibilityAdjustableAction { direction in
                    model.pickTime(time.addingTimeInterval(direction == .increment ? 900 : -900))
                }
                .accessibilityIdentifier("ai-history.slider")
                HStack {
                    Text(range.lowerBound.formatted(.dateTime.hour()))
                    Spacer()
                    Text("Now")
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.ctx(.secondary))
                .frame(height: 18)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: - One entry

    private var rightColumn: some View {
        GeometryReader { space in
            VStack(alignment: .leading, spacing: 0) {
                detail(listLimit: max(120, space.size.height - 360))
                Spacer(minLength: 0)
                statusLine
            }
            .padding(.top, 84)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func detail(listLimit: CGFloat) -> some View {
        if let detail = model.detail {
            if detail.isDamaged {
                note("This record can't be read, so nothing in it can be kept or undone.", id: "ai-history.damaged")
            } else {
                entry(detail, listLimit: listLimit).opacity(model.isChecking ? 0 : 1)
            }
        } else {
            note(model.selectedID == nil ? "Select an entry." : "Loading…", id: "ai-history.none")
        }
    }

    private func note(_ text: String, id: String) -> some View {
        Text(text)
            .foregroundStyle(Color.ctx(.secondary))
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status = model.status {
            VStack(alignment: .leading, spacing: 8) {
                Text(status)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ai-history.status")
                if model.lastGoBack != nil {
                    Button("Put it back") { model.putBack() }
                        .buttonStyle(.ctxOutline)
                        .disabled(model.isBusy)
                        .accessibilityHint("Brings back what Go back took out, in the notes you haven't changed since.")
                        .accessibilityIdentifier("ai-history.putBack")
                }
            }
            .padding(.top, 10)
        }
    }

    private func entry(_ detail: AIHistoryDetail, listLimit: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(detail.title)
                .font(.system(size: 22, design: .serif))
                .foregroundStyle(Color.ctx(.text))
                .frame(minHeight: 32, alignment: .leading)
                .offset(y: -2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("ai-history.title")
            VStack(alignment: .leading, spacing: 2) {
                if let asked = detail.asked { Text(asked).accessibilityIdentifier("ai-history.asked") }
            }
            .font(.system(size: 15))
            .foregroundStyle(Color.ctx(.secondary))
            .frame(minHeight: 22, alignment: .topLeading)
            .padding(.top, 9)
            .padding(.bottom, 21)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.panels.filter { $0.conflict.turn == detail.id }) { panel($0).padding(.bottom, 14) }
                        ForEach(detail.changes) { change($0, in: detail) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .frame(height: min(max(listHeight, 1), listLimit))
                .background { keys(.detail) }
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

            buttons(detail)
        }
    }

    /// In full once going back is what the person is about to do: the slider
    /// was moved, or the pointer or the keyboard is on the button. Always when
    /// it would drop changes that wait.
    static func saysWhatGoBackDoes(waiting: Int, picked: Bool, over: Bool, focused: Bool) -> Bool {
        waiting > 0 || picked || over || focused
    }

    private func buttons(_ detail: AIHistoryDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !detail.waiting.isEmpty {
                let count = detail.waiting.count
                HStack(spacing: 10) {
                    Button(count == 1 ? "Keep" : "Keep all \(count)") { model.keepAll() }
                        .buttonStyle(.ctxPrimary)
                        .accessibilityIdentifier("ai-history.keepAll")
                    Button(count == 1 ? "Drop" : "Drop all \(count)") { model.dropAll() }
                        .buttonStyle(.ctxOutline)
                        .accessibilityIdentifier("ai-history.dropAll")
                }
                .disabled(model.isBusy)
                .padding(.top, 30)
            }
            HStack(spacing: 10) {
                if detail.keptPaths.count > 1 {
                    Button { model.undoAll() } label: { Text(detail.undoAllTitle).frame(minWidth: 138) }
                        .buttonStyle(.ctxPrimary)
                        .disabled(model.isBusy)
                        .accessibilityIdentifier("ai-history.undoAll")
                }
                if let plan = model.goBackPlan {
                    Button("Go back to \(AIHistoryGoBack.clock(plan.time))") { model.goBack() }
                        .buttonStyle(.ctxOutline)
                        .disabled(model.isBusy || plan.isEmpty)
                        .onHover { isOverGoBack = $0 }
                        .focused($isOnGoBack)
                        .accessibilityLabel("Go back to \(AIHistoryGoBack.spoken(plan.time))")
                        .accessibilityHint(plan.sentence)
                        .accessibilityIdentifier("ai-history.goBack")
                }
            }
            .padding(.top, detail.waiting.isEmpty ? 30 : 10)
            if let plan = model.goBackPlan, Self.saysWhatGoBackDoes(
                waiting: plan.waiting, picked: model.pickedTime != nil, over: isOverGoBack, focused: isOnGoBack
            ) {
                Text(plan.sentence)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .accessibilityIdentifier("ai-history.goBackSentence")
            }
        }
    }

    // MARK: - One change

    private func change(_ change: AIHistoryChange, in detail: AIHistoryDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color.ctx(.lineSoft)).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                noteName(change).frame(width: 194, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    if change.sight == .open {
                        words(change)
                    } else {
                        Text("Its words are not shown.").foregroundStyle(Color.ctx(.secondary))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                actions(change, in: detail)
            }
            .padding(.top, 10)
            .padding(.bottom, 11)
            .frame(minHeight: 45, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 6).fill(model.selectedChange == change.id ? Color.ctx(.selected) : .clear))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedChange = change.id
            pane = .detail
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(model.selectedChange == change.id ? .isSelected : [])
        .accessibilityIdentifier("ai-history.change.\(change.id)")
        .id(change.id)
    }

    @ViewBuilder
    private func noteName(_ change: AIHistoryChange) -> some View {
        if !change.isFirst {
            Color.clear.frame(height: 1)
        } else if change.sight == .open {
            Button { model.open(change) } label: {
                Text(change.note).font(.system(size: 16)).foregroundStyle(Color.ctx(.text)).lineLimit(1).truncationMode(.tail)
                    .frame(height: 24, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 8)
            .accessibilityLabel("Open \(change.note)")
        } else {
            Text(change.note).font(.system(size: 16)).foregroundStyle(Color.ctx(.secondary)).frame(height: 24, alignment: .leading).padding(.trailing, 8)
        }
    }

    @ViewBuilder
    private func words(_ change: AIHistoryChange) -> some View {
        let words = change.words, isWhole = expanded.contains(change.id)
        let old = isWhole ? words.old : words.oldStart, new = isWhole ? words.new : words.newStart
        Text(Self.inline(old: old, new: new))
            .font(.system(size: 15))
            .frame(minHeight: 24, alignment: .leading)
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Old words: \(old.isEmpty ? "none" : old). New words: \(new.isEmpty ? "none" : new).")
            .accessibilityIdentifier("ai-history.words.\(change.id)")
        if let hint = words.hint { Text(hint).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)) }
        if !change.reason.isEmpty { Text(change.reason).font(.system(size: 14).italic()).foregroundStyle(Color.ctx(.secondary)) }
        if words.isCut {
            HStack(spacing: 8) {
                if !isWhole {
                    Text("\(words.shown.formatted()) of \(words.total.formatted()) characters shown").foregroundStyle(Color.ctx(.secondary))
                }
                Button(isWhole ? "Show less" : "Show all") { expanded.formSymmetricDifference([change.id]) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.ctx(.accent))
            }
            .font(.system(size: 14))
        }
    }

    @ViewBuilder
    private func actions(_ change: AIHistoryChange, in detail: AIHistoryDetail) -> some View {
        if change.state == .waiting {
            HStack(spacing: 12) {
                Button("Keep") { model.keep(change.id) }.accessibilityLabel("Keep this change in \(change.note)")
                Button("Drop") { model.drop(change.id) }.accessibilityLabel("Drop this change in \(change.note)")
            }
            .buttonStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(Color.ctx(.accent))
            .disabled(model.isBusy)
            .frame(width: 90, alignment: .trailing)
            .frame(minHeight: 24)
        } else if change.isFirstKept {
            // One per note, because it takes back all that was kept there.
            let title = detail.undoNoteTitle(change.path)
            Button(title) { model.undoNote(change.path) }
                .buttonStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color.ctx(.accent))
                .disabled(model.isBusy)
                .frame(width: title.count > 8 ? 130 : 60, alignment: .trailing)
                .frame(minHeight: 24)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("\(title) in \(change.note)")
                .accessibilityIdentifier("ai-history.undo.\(change.id)")
        } else {
            Text(AIHistoryReader.stateText([change.state])).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary))
        }
    }

    static func inline(old: String, new: String) -> AttributedString {
        var before = AttributedString(old), after = AttributedString(new)
        before.strikethroughStyle = .single
        before.foregroundColor = Color.ctx(.tertiary)
        after.foregroundColor = Color.ctx(.good)
        after.backgroundColor = Color.ctx(.good).opacity(0.16)
        return old.isEmpty || new.isEmpty ? before + after : before + AttributedString(" ") + after
    }

    // MARK: - A conflict

    private func panel(_ panel: AIHistoryPanel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if panel.sight == .gone {
                Text("This note is gone.").font(.headline).foregroundStyle(Color.ctx(.text))
                Button("Close") { model.dismiss(panel) }.buttonStyle(.ctxOutline).accessibilityLabel("Close: this note is gone")
            } else {
                Text(panel.note).foregroundStyle(Color.ctx(.secondary))
                Text("You and the AI changed this passage.").font(.headline).foregroundStyle(Color.ctx(.text))
                Text(panel.explanation).font(.callout).foregroundStyle(Color.ctx(.secondary))
                if panel.passages.isEmpty { Text("Its words are not shown.").foregroundStyle(Color.ctx(.secondary)) }
                ForEach(Array(panel.passages.enumerated()), id: \.offset) { index, passage in
                    HStack(alignment: .top, spacing: 16) {
                        side("Yours now", passage.current, id: "\(panel.id).yours.\(index)")
                        side("The other version", passage.other, id: "\(panel.id).other.\(index)")
                    }
                    if let hint = passage.hint { Text(hint).font(.callout).foregroundStyle(Color.ctx(.secondary)) }
                }
                HStack(spacing: 10) {
                    Button("Keep mine") { model.settle(panel, .current) }.buttonStyle(.ctxPrimary).accessibilityLabel("Keep mine in \(panel.note)")
                    Button("Use the other") { model.settle(panel, .other) }.buttonStyle(.ctxOutline).accessibilityLabel("Use the other in \(panel.note)")
                }
                .accessibilityHint(panel.explanation)
                .disabled(model.isBusy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.ctx(.panel), in: RoundedRectangle(cornerRadius: CtxMetrics.panelRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-history.panel.\(panel.id)")
    }

    private func side(_ title: String, _ text: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(Color.ctx(.secondary))
            Text(verbatim: text.isEmpty ? "(nothing)" : text).foregroundStyle(Color.ctx(.text)).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(text.isEmpty ? "nothing" : text)")
        .accessibilityIdentifier("ai-history.\(id)")
    }
}
