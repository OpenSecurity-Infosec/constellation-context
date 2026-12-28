import ContextAI
import ContextDomain
import ContextStore
import SwiftUI

/// The sizes of board 31.
enum CopyMetrics {
    static let space = "copy"
    static let top: CGFloat = 166
    static let card: CGFloat = 66
    static let gap: CGFloat = 14
    static let edge: CGFloat = 56
    static let idea: CGFloat = 30
    /// From the line between the columns to the cards on each side.
    static let beside: CGFloat = 36
}

/// "Yours" on the left, what an AI tried on a copy on the right. A piece is
/// dragged over, or taken with Return.
struct CopyPage: View {
    @Bindable var model: CopyModel
    @State private var position = ScrollPosition(y: 0)
    @State private var scroll = Scroll()
    /// One line of ideas is 30 high, and more push the cards down.
    @State private var ideasHeight: CGFloat = CopyMetrics.idea
    @FocusState private var isInField: Bool

    private struct Scroll: Equatable { var at: CGFloat = 0, most: CGFloat = 0 }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size, half = (size.width / 2).rounded(.down)
            let width = half - CopyMetrics.edge - CopyMetrics.beside
            ZStack(alignment: .topLeading) {
                Color.ctx(.window)
                Text(model.title).ctxLine(13, .tertiary).lineLimit(1).frame(width: max(0, size.width - 240)).position(x: size.width / 2, y: 22)
                    .accessibilityAddTraits(.isHeader)
                Rectangle().fill(Color.ctx(.line)).frame(width: 1, height: max(0, size.height - 48)).offset(x: half - 1, y: 48).accessibilityHidden(true)
                columns(width: width, half: half, height: size.height)
                header(width: width).offset(x: half + CopyMetrics.beside, y: 72)
                CopyHeading(text: "Yours").offset(x: CopyMetrics.edge, y: 72)
                foot(size)
                dragged(width: width)
            }
            .coordinateSpace(.named(CopyMetrics.space))
            .onAppear { model.divider = half }
            .onChange(of: half) { _, half in model.divider = half }
            .task(id: pulling(size.height)) { await scrollOn(pulling(size.height)) }
        }
        .ignoresSafeArea()
        .ctxWindowBorder()
    }

    private var top: CGFloat { CopyMetrics.top + (model.isSaying ? 0 : ideasShown - CopyMetrics.idea) }
    /// Three lines of them; the rest scrolls.
    private var ideasShown: CGFloat { min(max(ideasHeight, CopyMetrics.idea), 3 * CopyMetrics.idea + 16) }

    // MARK: - The cards

    private func columns(width: CGFloat, half: CGFloat, height: CGFloat) -> some View {
        let landing = model.landing
        return ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: CopyMetrics.gap) {
                    ForEach(model.mine) { card in
                        CopyCardView(card: card, isOpen: model.isOpen(mine: card.id), look: look(card, landing))
                            .onTapGesture { model.toggle(mine: card.id) }
                            .accessibilityAction { model.toggle(mine: card.id) }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CopyMetrics.space)) } action: { model.places[card.id] = $0 }
                            .overlay(alignment: .top) { if landing?.gap == card.id { CopyGap().offset(y: -8) } }
                            .overlay(alignment: .bottom) { if landing?.gap == model.mine.count, card.id == model.mine.count - 1 { CopyGap().offset(y: 8) } }
                    }
                    under.padding(.top, model.mine.isEmpty ? 8 : 38)
                }
                .frame(width: width, alignment: .topLeading)
                .padding(.leading, CopyMetrics.edge)
                .padding(.trailing, CopyMetrics.beside * 2)
                VStack(alignment: .leading, spacing: CopyMetrics.gap) {
                    if model.chosen == nil { nothingYet } else { theirs }
                }
                .frame(width: width, alignment: .topLeading)
            }
            .padding(.top, 10)
            .padding(.bottom, 150)
            .ctxAnimation(landing)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Scroll.self) { Scroll(at: $0.contentOffset.y, most: max(0, $0.contentSize.height - $0.containerSize.height)) } action: { scroll = $1 }
        .scrollIndicators(.never)
        .frame(height: max(0, height - top + 10))
        .offset(y: top - 10)
    }

    private var theirs: some View {
        ForEach(model.theirs) { card in
            CopyCardView(card: card, isOpen: model.open.contains(card.id), look: look(card), isFocused: model.focus == card.id) { model.take(card.id) }
                .onTapGesture { model.toggle(card.id) }
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .named(CopyMetrics.space))
                        .onChanged { model.pull(card.id, start: $0.startLocation, to: $0.location) }
                        .onEnded { _ in model.letGo() },
                    including: card.canBeTaken ? .all : .subviews)
                .pointerStyle(card.canBeTaken ? .grabIdle : nil)
                .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(CopyMetrics.space)).origin } action: { model.corners[card.id] = $0 }
                .accessibilityAction { model.toggle(card.id) }
                .accessibilityActions { if card.canBeTaken { Button("Take") { model.take(card.id) } } }
        }
    }

    private func look(_ card: CopyCard, _ landing: CopyModel.Landing?) -> CopyCardView.Look {
        if landing?.replaces == card.id { return .landing }
        return landing?.leaves == card.id ? .leaving : .plain
    }

    private func look(_ card: CopyCard) -> CopyCardView.Look {
        switch card.kind {
        case .fresh: .fresh
        case .taken: .leaving
        case .same, .changed: .plain
        }
    }

    @ViewBuilder private func dragged(width: CGFloat) -> some View {
        if let drag = model.drag, model.theirs.indices.contains(drag.piece) {
            CopyCardView(card: model.theirs[drag.piece], isOpen: false, look: .carried)
                .frame(width: width)
                .rotationEffect(.degrees(-2))
                .offset(x: drag.pointer.x - drag.grab.width, y: drag.pointer.y - drag.grab.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Pulled to an edge

    /// -1 and 1 while a piece is held at the top or the bottom of the cards.
    private func pulling(_ height: CGFloat) -> Int {
        guard let drag = model.drag, drag.pointer.x < model.divider else { return 0 }
        return drag.pointer.y < top ? -1 : drag.pointer.y > height - 110 ? 1 : 0
    }

    private func scrollOn(_ way: Int) async {
        while way != 0, !Task.isCancelled {
            position.scrollTo(y: min(max(0, scroll.at + CGFloat(way) * 9), scroll.most))
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    // MARK: - Over the copy

    private func header(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CopyHeading(text: model.chosen?.name ?? model.asking?.name ?? "On a copy")
                Spacer(minLength: 12)
                if let agent = model.chosen?.agent { CopyAgent(name: agent) }
            }
            if model.isSaying { field } else { ideas }
        }
        .frame(width: width, alignment: .topLeading)
    }

    private var ideas: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                WrappedRow(spacing: 8, lineSpacing: 8) {
                    ForEach(model.ideas, id: \.self) { idea in
                        Button(idea.name) { model.pick(idea) }
                            .buttonStyle(CopyIdeaStyle(isOn: model.isShown(idea)))
                            .accessibilityAddTraits(model.isShown(idea) ? .isSelected : [])
                            .help(idea.ask)
                    }
                    Button("Other…") { model.isSaying = true }.buttonStyle(CopyIdeaStyle(isOn: false, isQuiet: true)).accessibilityLabel("In your own words")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ideasHeight = $0 }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.chosenID, initial: true) { if let idea = model.ideas.first(where: model.isShown) { reader.scrollTo(idea) } }
        }
        .frame(height: ideasShown)
        .disabled(model.missing != nil)
    }

    private var field: some View {
        TextField("What should it try?", text: $model.words)
            .textFieldStyle(.plain)
            .font(.system(size: 14)).foregroundStyle(Color.ctx(.text))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
            .focused($isInField)
            .onSubmit { model.say() }
            .onExitCommand { model.stopSaying() }
            .onAppear { isInField = true }
    }

    @ViewBuilder private var nothingYet: some View {
        if model.missing != nil {
            EmptyView()
        } else if model.asking != nil {
            HStack(spacing: 12) {
                Text("Being written on a copy. This can take some minutes.").ctxLine(15, .secondary)
                Button("Stop") { model.stopAsking() }.buttonStyle(CopyIdeaStyle(isOn: false))
            }
            .padding(.top, 8)
        } else {
            Text("Pick one, or say it in your own words. An AI works on a copy of this note, and you drag over the pieces you like.")
                .ctxLine(15, .secondary).lineSpacing(4).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
        }
    }

    // MARK: - Under the note

    private var under: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(model.missing ?? (model.taken == 0 ? CopyModel.untouched : "⌘Z puts back what you took, one piece at a time.")).ctxLine(15, .secondary)
            if !model.old.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Older than 14 days: \(model.oldNames).").ctxLine(14, .secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(model.old.count == 1 ? "Throw it away" : "Throw them away") { model.throwOldAway() }.buttonStyle(CopyIdeaStyle(isOn: false))
                        Button(model.old.count == 1 ? "Keep it" : "Keep them") { model.keepOld() }.buttonStyle(CopyIdeaStyle(isOn: false))
                    }
                }
            }
        }
    }

    // MARK: - The pill

    private func foot(_ size: CGSize) -> some View {
        VStack(spacing: 12) {
            if let notice = model.notice {
                Text(notice).ctxLine(14, .textSoft).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 8).ctxPanel()
                    .frame(maxWidth: 620)
            }
            if model.chosen != nil {
                HStack(spacing: 8) {
                    Text(model.status).ctxLine(15).lineLimit(1)
                    Spacer(minLength: 12)
                    Button("Take it all") { model.takeAll() }.buttonStyle(CopyPillStyle(width: 110)).disabled(!model.canTakeAll)
                    Button("Throw the copy away") { model.throwAway() }.buttonStyle(CopyPillStyle(width: 156))
                }
                .padding(.leading, 24)
                .padding(.trailing, 19)
                .frame(width: 520, height: CtxMetrics.pillHeight)
                .ctxPanel(radius: CtxMetrics.pillHeight / 2)
                .accessibilityElement(children: .contain)
            }
        }
        .padding(.bottom, 36)
        .frame(width: size.width, height: size.height, alignment: .bottom)
    }
}

/// One piece. Closed it is its heading and what it begins with.
struct CopyCardView: View {
    enum Look { case plain, fresh, leaving, landing, carried }

    var card: CopyCard
    var isOpen: Bool
    var look: Look
    var isFocused = false
    var onTake: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(card.title).ctxLine(16, weight: .semibold).lineLimit(isOpen ? nil : 1).frame(minHeight: 24)
            // Open, a piece's first line stands with the others below.
            if !isOpen || !card.text.hasPrefix(detail) { Text(detail).ctxLine(14, card.saysMore ? .warn : .secondary).lineLimit(1).frame(height: 21) }
            if isOpen {
                Text(card.text).ctxLine(14, .textSoft).lineSpacing(4).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                if let onTake, card.canBeTaken { Button("Take this piece", action: onTake).buttonStyle(CopyIdeaStyle(isOn: false)).padding(.top, 12) }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, isOpen ? 12 : 0)
        .padding(.bottom, isOpen ? 0 : 1)
        .frame(maxWidth: .infinity, minHeight: CopyMetrics.card, alignment: .leading)
        .background {
            ZStack {
                shape.fill(Color.ctx(look == .carried ? .deep : .window)).shadow(color: .black.opacity(look == .carried ? 0.35 : 0), radius: 16, y: 10)
                shape.fill(tint)
            }
        }
        .overlay(shape.strokeBorder(Color.ctx(line), lineWidth: isFocused ? 2 : 1).allowsHitTesting(false))
        .opacity(look == .leaving ? 0.55 : 1)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOpen ? "Open" : "")
        .help(card.saysMore ? "Look at it closely: an AI may have made it up." : "")
    }

    private var detail: String {
        switch (look, card.saysMore) {
        case (.landing, _): "This one makes room for it"
        case (_, true): "Has a number or a link your note doesn’t have"
        default: card.detail
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    private var isGreen: Bool { look == .fresh || look == .landing || look == .carried }

    private var tint: Color {
        isGreen ? .ctx(.good).opacity(look == .carried ? 0.15 : 0.09) : .ctx(.panel).opacity(0.75)
    }

    private var line: ThemeToken { isFocused ? .accent : isGreen ? .good : .line }
}

/// Where a piece goes in between two others.
private struct CopyGap: View {
    var body: some View {
        Capsule().fill(Color.ctx(.good)).frame(height: 2).padding(.horizontal, 4).accessibilityHidden(true)
    }
}

private struct CopyHeading: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 22, design: .serif)).foregroundStyle(Color.ctx(.text)).lineLimit(1).frame(height: 32).accessibilityAddTraits(.isHeader)
    }
}

/// The round letter and the name, as everywhere an AI is named.
private struct CopyAgent: View {
    var name: String
    var body: some View {
        HStack(spacing: 8) {
            Text(HeldAgent.letter(name)).ctxLine(12, .deep, weight: .semibold).frame(width: 20, height: 20).background(Circle().fill(Color.ctx(HeldAgent.token(name))))
                .accessibilityHidden(true)
            Text(name).ctxLine(14, .secondary).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Made by \(name)")
    }
}

/// 30 high, light while it is the one that shows.
private struct CopyIdeaStyle: ButtonStyle {
    var isOn: Bool
    /// Words only, for the way to one's own words.
    var isQuiet = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
        configuration.label
            .font(.system(size: 14)).foregroundStyle(Color.ctx(isOn ? .deep : isQuiet ? .secondary : .text)).lineLimit(1).fixedSize()
            .padding(.horizontal, isQuiet ? 8 : 16)
            .frame(height: CopyMetrics.idea)
            .background(shape.fill(isOn ? Color.ctx(.text) : .clear))
            .overlay(shape.strokeBorder(isQuiet ? .clear : Color.ctx(isOn ? .text : .faint), lineWidth: 1))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
            .ctxFocusRing(radius: CtxMetrics.buttonRadius)
    }
}

/// The pill's buttons, as wide as they are drawn.
private struct CopyPillStyle: ButtonStyle {
    var width: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
        configuration.label
            .font(.system(size: 14)).foregroundStyle(Color.ctx(.text)).lineLimit(1)
            .frame(width: width, height: 34)
            .overlay(shape.strokeBorder(Color.ctx(.faint), lineWidth: 1))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
            .ctxFocusRing(radius: CtxMetrics.buttonRadius)
    }
}
