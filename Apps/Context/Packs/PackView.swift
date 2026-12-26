import AppKit
import ContextAutomation
import ContextDomain
import ContextIndex
import SwiftUI

/// A pack in place of its plain note: what goes along on the left, what it
/// costs, who may read it and who did on the right.
struct PackView: View {
    let note: LibraryNoteContext
    @State private var model: PackModel

    init(note: LibraryNoteContext) {
        self.note = note
        _model = State(initialValue: PackModel.of(note.model))
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = max(1, ContextSettings.shared.fontSize / 18)
            let layout = PackLayout(width: proxy.size.width, scale: scale)
            ZStack(alignment: .bottomTrailing) {
                if layout.isWide {
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView {
                            PackList(model: model, scale: scale)
                                .padding(.top, 32).padding(.bottom, 40)
                                .padding(.leading, layout.leading).padding(.trailing, PackLayout.gap)
                        }
                        Rectangle().fill(Color.ctx(.line)).frame(width: 1).padding(.top, 12).padding(.bottom, 64)
                        VStack(alignment: .leading, spacing: 0) {
                            ScrollView {
                                PackFacts(model: model, scale: scale).padding(.top, 36).padding(.bottom, 16)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            PackActions(model: model, scale: scale).padding(.top, 14).padding(.bottom, 72)
                        }
                        .frame(width: layout.right)
                        .padding(.horizontal, 35)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 32) {
                            PackList(model: model, scale: scale)
                            Rectangle().fill(Color.ctx(.line)).frame(height: 1)
                            PackFacts(model: model, scale: scale)
                            PackActions(model: model, scale: scale)
                        }
                        .padding(.top, 32).padding(.bottom, 40)
                        .padding(.leading, layout.leading).padding(.trailing, PackLayout.gap)
                    }
                }
                if model.isAsking {
                    PackQuestion(model: model, scale: scale)
                        .frame(width: min(440, proxy.size.width - 40))
                        .padding(.trailing, layout.isWide ? 35 : 20).padding(.bottom, layout.isWide ? 72 : 20)
                        .transition(.opacity)
                }
            }
        }
        .ctxAnimation(model.isAsking)
        .dropDestination(for: URL.self) { files, _ in model.drop(files) }
        .onChange(of: Shown(id: note.id, text: note.text), initial: true) { _, now in model.show(now.id, text: now.text) }
        .onChange(of: note.model.heard) { _, heard in model.hear(heard.paths) }
        .accessibilityIdentifier("pack")
    }

    private struct Shown: Equatable {
        var id: LibraryItemID
        var text: String
    }
}

/// Where the line between the two columns stands.
struct PackLayout: Equatable {
    /// Beside the list, where a row's cross and dots appear.
    static let gap: CGFloat = 56

    var isWide: Bool
    var leading: CGFloat
    var right: CGFloat

    init(width: CGFloat, scale: CGFloat) {
        right = (316 * scale).rounded()
        leading = width >= 1_060 ? 96 : 48
        isWide = width - right - 72 - leading - Self.gap >= 380 * scale
    }
}

// MARK: - The list

private struct PackList: View {
    @Bindable var model: PackModel
    var scale: CGFloat
    @State private var isAddingAI = false
    @State private var isAdding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PackTitle(model: model, scale: scale).offset(y: -3)
            Text(subtitle).ctxLine(15 * scale, .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 22 * scale)
                .padding(.top, 6)
            if model.manifest.clientData { agents.padding(.top, 13) }
            ReadingFromList(rows: model.rows, scale: scale, takeOut: { model.takeOut($0.id) }, choices: choices)
                .padding(.top, model.manifest.clientData ? 27 : 24)
                .opacity(model.isLooking && model.seen == nil && model.trouble == nil ? 0.5 : 1)
            Button { isAdding = true } label: {
                Text("+ Drop in a note, file or board").ctxLine(15 * scale, .secondary)
                    .frame(minHeight: 22 * scale).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ctxFocusRing(radius: 4)
            .popover(isPresented: $isAdding, arrowEdge: .bottom) { PackAdd(model: model) { isAdding = false } }
            .padding(.top, 18)
            .accessibilityLabel("Add a note, file, board or tag")
            .accessibilityIdentifier("pack.add")
            if let notice = model.notice {
                Text(notice).ctxLine(14 * scale, .secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .accessibilityIdentifier("pack.notice")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitle: String {
        if model.manifest.items.isEmpty { return "Put in what an AI needs to know. It goes along whenever the AI opens this pack." }
        if !model.manifest.clientData { return "Goes along whenever an AI opens \(model.name)" }
        return model.manifest.allowedAIs.isEmpty ? PackModel.nobody : "Goes along whenever one of these opens \(model.name)"
    }

    /// Who may open a Client data pack.
    private var agents: some View {
        FlowRow(spacing: 26, lineSpacing: 6) {
            ForEach(model.manifest.allowedAIs, id: \.self) { ai in
                Menu {
                    Button(model.shownFor == ai ? "Show What Any AI Gets" : "Show What It Gets") { model.show(for: model.shownFor == ai ? nil : ai) }
                    Button("Take Off the List") { model.unlist(ai) }
                } label: {
                    HStack(spacing: 8) {
                        AgentDot(name: ai, shown: AgentLabel.title(ai))
                        Text(AgentLabel.title(ai)).ctxLine(15 * scale).lineLimit(1)
                    }
                    .frame(minHeight: 22 * scale).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(ai)
                .accessibilityLabel("\(AgentLabel.title(ai)) may open this pack")
                .accessibilityIdentifier("pack.ai.\(ai)")
            }
            Button { isAddingAI = true } label: {
                Text("+").ctxLine(18 * scale, .secondary)
                    .frame(minWidth: 20, minHeight: 22 * scale).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ctxFocusRing(radius: 4)
            .popover(isPresented: $isAddingAI, arrowEdge: .bottom) { PackAddAI(model: model) { isAddingAI = false } }
            .help("Let another AI open it")
            .accessibilityLabel("Add an AI that may open this pack")
            .accessibilityIdentifier("pack.ai.add")
        }
    }

    @ViewBuilder private func choices(_ row: ReadingFromRow) -> some View {
        let items = model.manifest.items
        if items.indices.contains(row.id) {
            if items[row.id].path != nil { Button("Open") { model.open(row.id) } }
            if case .file(let path, _, let wordsOnly) = items[row.id], PackReader.ending(path) == "pdf" || PackReader.isPicture(path) {
                if PackReader.ending(path) == "pdf" { Button("Choose Pages…") { model.choosePages(row.id) } }
                Button(wordsOnly ? "Send the Pictures Too" : "Send the Words Only") { model.sendWordsOnly(row.id, !wordsOnly) }
            }
            Divider()
        }
    }
}

/// The name, which a click changes.
private struct PackTitle: View {
    var model: PackModel
    var scale: CGFloat
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        TextField("Name", text: $typed)
            .textFieldStyle(.plain)
            .font(.system(size: 36 * scale, design: .serif))
            .foregroundStyle(Color.ctx(.text))
            .focused($isTyping)
            .frame(height: 46 * scale)
            .onSubmit { isTyping = false }
            .onExitCommand { typed = model.name; isTyping = false }
            .onChange(of: isTyping) { _, now in if !now { settle() } }
            .onChange(of: model.name, initial: true) { _, now in if !isTyping { typed = now } }
            .onChange(of: model.id) { typed = model.name }
            .accessibilityLabel("Name of the pack")
            .accessibilityIdentifier("pack.name")
    }

    private func settle() {
        model.rename(to: typed)
        typed = model.name
    }
}

/// Side by side, and on to the next line when there is no more room.
struct FlowRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func places(_ width: CGFloat, _ views: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line + lineSpacing, 0) }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        places(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, places(bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
}

// MARK: - The facts

private struct PackFacts: View {
    @Bindable var model: PackModel
    var scale: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            total
            if let trouble = model.trouble {
                line(trouble, .warn).padding(.top, 10)
            } else {
                ReadingFromBar(rows: model.rows).padding(.top, 10)
                VStack(alignment: .leading, spacing: 3) {
                    if let weight = model.weight { line(weight) }
                    if let saving = model.saving {
                        Button { model.sendWordsOnly(saving.index) } label: {
                            line(saving.title, .accent).multilineTextAlignment(.leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .ctxFocusRing(radius: 4)
                        .accessibilityIdentifier("pack.wordsOnly")
                    }
                    if let leftOut = model.leftOut { line(leftOut, .warn) }
                    if let covered = model.seen?.blackedOut { line(covered) }
                }
                .padding(.top, 10)
            }
            clientData.padding(.top, 40)
            lastUsed.padding(.top, 34)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ text: String, _ token: ThemeToken = .secondary) -> some View {
        Text(text).ctxLine(14 * scale, token)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 21 * scale)
    }

    private var total: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(model.seen == nil ? "–" : model.total.formatted())
                .font(.system(size: 36 * scale, design: .serif))
                .foregroundStyle(Color.ctx(.text))
                .fixedSize()
                .contentTransition(.identity)
            Text(model.shownFor.map { "tokens for \(AgentLabel.title($0))" } ?? "tokens").ctxLine(15 * scale, .secondary).lineLimit(1).offset(y: 3)
        }
        .frame(height: 46 * scale)
        .offset(y: -3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pack.total")
    }

    private var clientData: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                heading("Client data")
                Spacer()
                CtxToggle(label: "Client data", isOn: $model.isClientData)
                    .accessibilityIdentifier("pack.clientData")
            }
            Text(model.manifest.clientData ? PackModel.clientDataOn : PackModel.clientDataOff)
                .ctxLine(15 * scale, .secondary).lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7)
            if model.manifest.clientData {
                Text(PackModel.notALock)
                    .ctxLine(13 * scale, .tertiary).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }

    private var lastUsed: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Last used")
            if model.uses.isEmpty {
                line("No AI has opened it yet.").padding(.top, 7)
            } else {
                TimelineView(.everyMinute) { _ in
                    VStack(spacing: 14) {
                        ForEach(model.uses.prefix(4)) { use in
                            HStack(spacing: 8) {
                                AgentDot(name: use.agent, shown: AgentLabel.title(use.agent))
                                Text(AgentLabel.title(use.agent)).ctxLine(15 * scale).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(PackReader.ago(use.at, now: model.env.now())).ctxLine(14 * scale, .secondary).fixedSize()
                            }
                            .frame(minHeight: 22 * scale)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.top, 5)
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).ctxLine(16 * scale, weight: .semibold).frame(minHeight: 24 * scale).accessibilityAddTraits(.isHeader)
    }
}

private struct PackActions: View {
    var model: PackModel
    var scale: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let why = model.cannotAsk {
                Text(why).ctxLine(13 * scale, .tertiary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button { model.copy() } label: { Text("Copy for any AI").frame(maxWidth: .infinity) }
                    .buttonStyle(.ctxPrimary)
                    .disabled(model.seen?.result.items.contains(where: \.isIncluded) != true)
                    .help("Copies the words as clean Markdown")
                    .accessibilityIdentifier("pack.copy")
                Button { model.isAsking = true } label: { Text("Try a question").frame(maxWidth: .infinity) }
                    .buttonStyle(.ctxOutline)
                    .disabled(!model.canAsk)
                    .accessibilityIdentifier("pack.try")
            }
            .lineLimit(1)
        }
    }
}

// MARK: - Trying a question

private struct PackQuestion: View {
    @Bindable var model: PackModel
    var scale: CGFloat
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Ask what this pack should answer", text: $model.question, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16 * scale))
                .foregroundStyle(Color.ctx(.text))
                .lineLimit(1...4)
                .focused($isTyping)
                .onSubmit { model.ask() }
                .accessibilityLabel("Question")
                .accessibilityIdentifier("pack.question")
            answer
            HStack(spacing: 8) {
                Text("Sends the pack and your question. Nothing is kept.").ctxLine(13, .tertiary)
                Spacer(minLength: 0)
                Button("Close") { model.closeQuestion() }.buttonStyle(.ctxOutline).keyboardShortcut(.cancelAction)
                if model.asking == .working || isStreaming {
                    Button("Stop") { model.stopAsking() }.buttonStyle(.ctxPrimary)
                } else {
                    Button("Ask") { model.ask() }.buttonStyle(.ctxPrimary)
                        .disabled(model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canAsk)
                        .accessibilityIdentifier("pack.ask")
                }
            }
        }
        .padding(18)
        .ctxPanel(radius: CtxMetrics.popoverRadius, popover: true)
        .onAppear { isTyping = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Try a question")
    }

    private var isStreaming: Bool { if case .answer(_, isDone: false) = model.asking { true } else { false } }

    @ViewBuilder private var answer: some View {
        switch model.asking {
        case .ready: EmptyView()
        case .working: Text("Reading the pack…").ctxLine(14 * scale, .secondary)
        case .answer(let text, _):
            ScrollView {
                Text(PromptBoxView.readable(text))
                    .font(.system(size: 16 * scale, design: .serif)).lineSpacing(6)
                    .foregroundStyle(Color.ctx(.text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("pack.answer")
            }
            .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
        case .failed(let why, let needsSettings):
            HStack {
                Text(why).ctxLine(14 * scale, .warn).fixedSize(horizontal: false, vertical: true)
                if needsSettings { Button("Settings…") { model.env.openSettings() }.buttonStyle(.ctxOutline) }
            }
        }
    }
}
