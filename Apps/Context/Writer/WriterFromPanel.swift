import AppKit
import ContextAI
import ContextDomain
import SwiftUI

/// Board 39: what the writer writes from, beside the page. It opens with ⌥
/// held over the faded words or from the menu, and goes with Esc, a click
/// beside it or the next key on the page.
@MainActor
final class WriterFromPanel {
    static let size = NSSize(width: 500, height: 664), margin: CGFloat = 40, top: CGFloat = 56

    private weak var writer: WriterExtension?
    private(set) var host: NSView?
    var isOpen: Bool { host != nil }

    init(_ writer: WriterExtension) { self.writer = writer }

    func open(readingAll: Bool = false) {
        guard host == nil, let writer, let view = writer.page, let scroll = view.enclosingScrollView, let content = view.window?.contentView else { return }
        // Over the whole window on the overlay; elsewhere over the page alone.
        let container: NSView = content is ZenContainerView ? content : scroll
        let hosting = NSHostingView(rootView: WriterFromView(writer: writer, isReadingAll: readingAll) { [weak self] in self?.close() })
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.sizingOptions = []
        container.addSubview(hosting, positioned: .above, relativeTo: nil)
        let wide = hosting.widthAnchor.constraint(equalToConstant: Self.size.width), tall = hosting.heightAnchor.constraint(equalToConstant: Self.size.height)
        (wide.priority, tall.priority) = (.defaultHigh, .defaultHigh)
        let top = container === content ? Self.top : max(8, Self.top - (container.convert(container.bounds, to: nil).maxY < content.bounds.maxY - 1 ? ZenMetrics.headerHeight : 0))
        NSLayoutConstraint.activate([
            wide, tall, hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.margin),
            hosting.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            hosting.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16),
            hosting.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -16),
        ])
        host = hosting
        // The page moves aside where there is room for both.
        if scroll.bounds.width >= 900 { view.sideRoom = Self.size.width + Self.margin }
        container.layoutSubtreeIfNeeded()
    }

    func close() {
        guard let host else { return }
        self.host = nil
        let window = host.window, hadKeys = (window?.firstResponder as? NSView)?.isDescendant(of: host) == true
        host.removeFromSuperview()
        writer?.page?.sideRoom = 0
        if hadKeys, let view = writer?.page { window?.makeFirstResponder(view) }
    }

    /// Whether a click there is the panel's.
    func holds(_ point: NSPoint) -> Bool { host.map { $0.convert($0.bounds, to: nil).contains(point) } ?? false }
}

/// The five parts in the order of the board, with their colors.
enum WriterFromPart: CaseIterable {
    case pages, facts, voice, skills

    var kind: PartsSource.Kind {
        switch self {
        case .pages: .page
        case .facts: .fact
        case .voice: .voice
        case .skills: .skill
        }
    }

    var tint: ThemeToken {
        switch self {
        case .pages: .live
        case .facts: .good
        case .voice: .strategy
        case .skills: .warn
        }
    }

    func title(_ count: Int) -> String {
        switch self {
        case .pages: "Pages like it that you wrote"
        case .facts: "Facts it can use"
        case .voice: "How you write"
        case .skills: count == 1 ? "Skill" : "Skills"
        }
    }

    static func of(_ kind: PartsSource.Kind) -> WriterFromPart { allCases.first { $0.kind == kind } ?? .pages }
}

struct WriterFromView: View {
    let writer: WriterExtension
    @State var isReadingAll = false
    var close: () -> Void
    @State private var isAdding = false
    @State private var showsAllLeftOut = false

    private var from: WriterFrom { writer.from }

    var body: some View {
        Group {
            if isReadingAll { WriterPromptView(request: writer.request) { isReadingAll = false } } else { list }
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ctxPanel(radius: 14, popover: true)
        .onExitCommand(perform: close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What it’s writing from")
        .accessibilityIdentifier("writer.from")
    }

    // MARK: The list

    private var list: some View {
        let plan = from.plan, room = plan.parts.roomTokens ?? 0, total = writer.request?.tokens ?? PartsPlan.tokens(system: plan.parts.systemText, page: "")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("What it’s writing from")
                    .font(.system(size: 22, design: .serif)).foregroundStyle(Color.ctx(.text))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Text("\(Self.short(total)) of \(Self.short(room))").ctxLine(14, .secondary).monospacedDigit()
                    .help("About \(total.formatted()) of \(room.formatted()) tokens")
                    .accessibilityIdentifier("writer.from.total")
            }
            .frame(height: 32)
            ReadingFromBar(rows: Self.bar(plan, total: total, room: room)).padding(.top, 16)
            ViewThatFits(in: .vertical) {
                sections(plan)
                ScrollView(.vertical) { sections(plan) }.scrollIndicators(.automatic)
            }
            .padding(.top, 20)
            .layoutPriority(-1)
            Rectangle().fill(Color.ctx(.line)).frame(height: 1).padding(.top, 4)
            leftOut(plan.leftOut)
            HStack(spacing: 40) {
                link("+ Add a page", id: "add") { isAdding = true }
                    .disabled(from.places?.reader == nil)
                    .popover(isPresented: $isAdding, arrowEdge: .bottom) { WriterAddPage(from: from) { isAdding = false } }
                link("Read the whole prompt", id: "prompt") { isReadingAll = true }
            }
            .frame(height: 22)
            .padding(.top, 19)
        }
    }

    private func sections(_ plan: PartsPlan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(WriterFromPart.allCases, id: \.self) { part in
                let picks = plan.picks.filter { $0.kind == part.kind }
                if !picks.isEmpty || part == .pages {
                    HStack(spacing: 9) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.ctx(part.tint)).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text(part.title(picks.count)).ctxLine(14, weight: .semibold).accessibilityAddTraits(.isHeader)
                    }
                    .frame(height: 21)
                    if picks.isEmpty {
                        Text(noPages).ctxLine(14, .secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 18).padding(.top, 5).padding(.bottom, 9)
                    }
                    ForEach(picks) { row($0) }
                    Spacer().frame(height: 13)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var noPages: String {
        if from.isLooking { return "Looking through your notes…" }
        if from.places == nil { return "This note is not in your own vault, so only the page itself goes along." }
        let tags = from.learnFrom.map { $0.hasPrefix("#") ? $0 : "#" + $0 }
        if tags.isEmpty { return "None: no tag is set to learn from in Settings, Writing." }
        return "None fits this page. It learns from pages tagged \(tags.formatted(.list(type: .or)))."
    }

    private func row(_ pick: PartsPick) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: -1) {
                Text(pick.title).ctxLine(15).lineLimit(1).truncationMode(.middle).frame(height: 22).help(pick.title)
                Text(pick.why).ctxLine(14, .secondary).lineLimit(1).truncationMode(.tail).frame(height: 20).help(pick.why)
            }
            Spacer(minLength: 0)
            Text(pick.tokens.formatted()).ctxLine(14, .secondary).monospacedDigit().frame(height: 22).padding(.top, 1)
                .accessibilityLabel("\(pick.tokens.formatted()) tokens")
            Button { from.takeOut(pick.id) } label: {
                Path { p in
                    p.move(to: CGPoint(x: 5, y: 7)); p.addLine(to: CGPoint(x: 13, y: 15))
                    p.move(to: CGPoint(x: 13, y: 7)); p.addLine(to: CGPoint(x: 5, y: 15))
                }
                .stroke(Color.ctx(.secondary), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                .frame(width: 18, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).ctxFocusRing(radius: 4)
            .help("Leave it out on this page")
            .accessibilityLabel("Take out \(pick.title)")
            .accessibilityIdentifier("writer.from.takeOut.\(pick.title)")
        }
        .padding(.leading, 18)
        .padding(.top, 5)
        .frame(height: 50, alignment: .top)
        .accessibilityElement(children: .contain)
    }

    // MARK: Left out

    @ViewBuilder private func leftOut(_ items: [PartsLeftOut]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Left out").ctxLine(14, weight: .semibold).frame(height: 21).accessibilityAddTraits(.isHeader)
            if items.isEmpty {
                Text("Nothing that would fit here.").ctxLine(14, .secondary).frame(height: 22).padding(.top, 3)
            } else if showsAllLeftOut {
                ScrollView { lines(items) }.frame(maxHeight: 150).padding(.top, 3)
            } else {
                lines(Array(items.prefix(items.count == 3 ? 3 : 2))).padding(.top, 3)
                if items.count > 3 {
                    link("and \(items.count - 2) more", id: "more", size: 14) { showsAllLeftOut = true }.frame(height: 22)
                }
            }
        }
        .padding(.top, 13)
    }

    private func lines(_ items: [PartsLeftOut]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 10) {
                    Text("\(item.title), because \(item.why)").ctxLine(14, .secondary).lineLimit(1).truncationMode(.middle).help("\(item.title), because \(item.why)")
                    if item.isByHand { link("Put back", id: "putBack.\(item.title)", size: 14) { from.putBack(item.id) } }
                }
                .frame(height: 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func link(_ title: String, id: String, size: CGFloat = 15, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).ctxLine(size, .accent).contentShape(Rectangle()) }
            .buttonStyle(.plain).ctxFocusRing(radius: 4).fixedSize()
            .accessibilityIdentifier("writer.from.\(id)")
    }

    // MARK: Numbers

    /// "3.9k", "4k", "820".
    static func short(_ tokens: Int) -> String {
        guard tokens >= 1_000 else { return tokens.formatted() }
        return (Double(tokens) / 1_000).formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) + "k"
    }

    /// The page and what the writer is told, each part, and what is free. The
    /// parts add up to the request.
    static func bar(_ plan: PartsPlan, total: Int, room: Int) -> [ReadingFromRow] {
        func piece(_ id: Int, _ title: String, _ cost: Int, _ tint: ThemeToken) -> ReadingFromRow {
            ReadingFromRow(id: id, item: nil, title: title, detail: "", cost: cost, tint: tint, thumb: ReadingFromThumb(icon: .note))
        }
        let parts = WriterFromPart.allCases.map { part in (part, plan.picks.filter { $0.kind == part.kind }) }
        let picked = plan.picks.reduce(0) { $0 + $1.tokens }
        var bar = [piece(0, "This page and what it’s told", max(0, total - picked), .accent)]
        for (part, picks) in parts {
            let cost = picks.reduce(0) { $0 + $1.tokens }
            bar.append(piece(bar.count, part.title(picks.count), cost, part.tint))
        }
        bar.append(piece(bar.count, "Free", max(0, room - total), .faint))
        return bar
    }
}

/// The request as text, word for word.
private struct WriterPromptView: View {
    var request: WriterRequest?
    var back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("The whole prompt").font(.system(size: 22, design: .serif)).foregroundStyle(Color.ctx(.text)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Button(action: back) { Text("Back to the list").ctxLine(15, .accent) }
                    .buttonStyle(.plain).ctxFocusRing(radius: 4).accessibilityIdentifier("writer.from.back")
            }
            .frame(height: 32)
            Text(line).ctxLine(14, .secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            if let request {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("First").ctxLine(14, weight: .semibold)
                        Text(request.system).ctxLine(14, .textSoft).lineSpacing(5).accessibilityIdentifier("writer.from.prompt.system")
                        Text("Then the page, up to the caret").ctxLine(14, weight: .semibold).padding(.top, 8)
                        Text(request.page).ctxLine(14, .textSoft).lineSpacing(5).accessibilityIdentifier("writer.from.prompt.page")
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.ctx(.window)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ctx(.line), lineWidth: 1))
                .padding(.top, 14)
            }
        }
    }

    private var line: String {
        guard let request else { return "Put the caret where you write to see what would go." }
        let size = "About \(request.tokens.formatted()) tokens."
        return request.model.map { "Sent to \(WriterSettingsMap.displayName($0)), word for word. \(size)" } ?? "What goes with the next suggestion, word for word. \(size)"
    }
}

/// "Add a page": any note by its name. It still has to pass every rule, and
/// when it does not, its line under "Left out" says why.
private struct WriterAddPage: View {
    let from: WriterFrom
    var done: () -> Void
    @State private var query = ""
    @State private var found: [PackChoice]?
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find a page of yours", text: $query)
                .textFieldStyle(.plain).font(.system(size: 15)).focused($isTyping)
                .onSubmit { if let first = found?.first { pick(first) } }
                .padding(.horizontal, 10).padding(.top, 4)
                .accessibilityIdentifier("writer.from.add.search")
            Rectangle().fill(Color.ctx(.lineSoft)).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found ?? []) { choice in PackPick(icon: .note, title: choice.title, detail: choice.place) { pick(choice) } }
                    if found?.isEmpty == true { Text("Nothing has that name.").ctxLine(14, .tertiary).padding(10) }
                }
            }
            .frame(height: 280)
        }
        .padding(8)
        .frame(width: 380)
        .background(Color.ctx(.panel))
        .task(id: query) {
            let pages = await from.pages(named: query)
            if !Task.isCancelled { found = pages }
        }
        .onAppear { isTyping = true }
    }

    private func pick(_ choice: PackChoice) {
        if let path = choice.item.path { from.add(path) }
        done()
    }
}
