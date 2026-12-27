import AppKit
import ContextDocuments
import ContextDomain
import InkCore
import SwiftUI

/// The sizes of board 17, in points.
enum WalkthroughLook {
    static let header: CGFloat = 49
    static let nameTop: CGFloat = 14
    static let nameInset: CGFloat = 24
    static let pictureInset: CGFloat = 41
    static let pill = CGSize(width: 580, height: 52)
    static let pillBottom: CGFloat = 35
    /// Kept free under what matters, so the pill never covers it.
    static let foot: CGFloat = 100
    static let row: CGFloat = 42
    /// Below this the panes stand under each other.
    static let narrow: CGFloat = 720

    /// The one color of the pointer. It lies on pictures and pages, which are
    /// the same in every theme, so it is too.
    static let pointer = Color(nsColor: ContextTheme.hex("D6336C"))
    static let pointerLine: CGFloat = 3
}

/// In the walkthrough's own coordinate system, including scroll offsets.
/// The header, the controls and the area between panes have no target.
struct WalkthroughLayout: Equatable {
    var panes: [Int: CGRect] = [:]
    var controls = CGRect.zero

    func pane(at point: CGPoint, in bounds: CGRect) -> Int? {
        guard bounds.contains(point), point.y >= WalkthroughLook.header, !controls.isEmpty,
              !controls.contains(point) else { return nil }
        let hits = panes.filter { $0.value.contains(point) }
        return hits.count == 1 ? hits.first?.key : nil
    }
}

private struct WalkthroughFrames: PreferenceKey {
    static let defaultValue = WalkthroughLayout()
    static func reduce(value: inout WalkthroughLayout, nextValue: () -> WalkthroughLayout) {
        let next = nextValue()
        if !next.controls.isEmpty { value.controls = next.controls }
        value.panes.merge(next.panes) { _, new in new }
    }
}

struct WalkthroughView: View {
    let model: WalkthroughModel

    var body: some View {
        // Reading the theme here draws everything again when it changes.
        let _ = ContextTheme.current
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    Text(model.place)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.ctx(.tertiary))
                        .lineLimit(1)
                        .padding(.horizontal, 90) // clear of the window's buttons
                        .frame(maxWidth: .infinity)
                        .frame(height: WalkthroughLook.header - 2)
                        .padding(.bottom, 2)
                    line(vertical: false)
                    panes(proxy.size)
                }
                pill(min(WalkthroughLook.pill.width, proxy.size.width - 32))
                    .background(GeometryReader { pill in
                        Color.clear.preference(key: WalkthroughFrames.self, value: WalkthroughLayout(controls: pill.frame(in: .global)))
                    })
                    .padding(.bottom, WalkthroughLook.pillBottom)
            }
        }
        .background(Color.ctx(.window))
        .onPreferenceChange(WalkthroughFrames.self) { [weak model] frames in
            MainActor.assumeIsolated { model?.layout = frames }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Walkthrough from \(model.agent): \(model.walkthrough.title)")
        .accessibilityIdentifier("walkthrough")
    }

    private func line(vertical: Bool) -> some View {
        Color.ctx(.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }

    // MARK: Panes

    @ViewBuilder
    private func panes(_ size: CGSize) -> some View {
        // Taken once: SwiftUI can ask for an old pane again after the step has
        // changed, and the new one may have fewer.
        let (step, contents, index) = (model.step, model.contents, model.index)
        let count = step.panes.count
        let pane = { (number: Int) in
            self.pane(number, of: step, content: contents.indices.contains(number) ? contents[number] : nil, index: index)
        }
        if size.height < 480 || (count > 1 && size.width < WalkthroughLook.narrow) {
            // A caption and the fixed controls can otherwise squeeze a pane
            // down to zero height. Scroll only the presentation, never the note.
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { number in
                        if number > 0 { line(vertical: false) }
                        pane(number).frame(height: number == 0 ? 520 : 340)
                    }
                }
                .padding(.bottom, WalkthroughLook.foot)
            }
            .id(index)
        } else if count == 1 {
            pane(0)
        } else {
            HStack(spacing: 0) {
                pane(0).frame(width: (size.width / 2).rounded() + 1)
                line(vertical: true)
                VStack(spacing: 0) {
                    pane(1)
                    if count > 2 {
                        line(vertical: false)
                        pane(2)
                    }
                }
            }
        }
    }

    private func pane(_ number: Int, of step: Walkthrough.Step, content: WalkthroughContent?, index: Int) -> some View {
        WalkthroughPaneView(
            pane: step.panes[number],
            content: content,
            caption: number == 0 ? step.caption : nil,
            isAtFoot: number == step.panes.count - 1 || number == 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(GeometryReader { pane in
            Color.clear.preference(key: WalkthroughFrames.self, value: WalkthroughLayout(panes: [number: pane.frame(in: .global)]))
        })
        // An overlay keeps the same content under the pointer and leaves the
        // underlying editor, scroll position and first responder alone.
        .overlay(alignment: .topTrailing) {
            let badges = model.badges(for: number)
            if !badges.isEmpty {
                Text(badges.joined(separator: " · "))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.ctx(.deep))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.ctx(.accent), in: Capsule())
                    .padding(10)
                    .accessibilityLabel("Spoken reference: \(badges.joined(separator: ", "))")
                    .accessibilityIdentifier("walkthrough.references.\(number)")
                    .allowsHitTesting(false)
            }
        }
        // Another step is another pane, also when it shows the same file.
        .id("\(index)-\(number)")
    }

    // MARK: The pill

    private func pill(_ width: CGFloat) -> some View {
        CtxPillBar(width: width) {
            Text(model.agent.prefix(1).uppercased())
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.ctx(.deep))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.ctx(.accent)))
                .help("Shown by \(model.agent)")
                .accessibilityLabel("Shown by \(model.agent)")
            Text(model.walkthrough.title)
                .font(.system(size: 15))
                .foregroundStyle(Color.ctx(.text))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(model.walkthrough.title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            Text(model.progress)
                .font(.system(size: 14))
                .monospacedDigit()
                .foregroundStyle(Color.ctx(.secondary))
                .fixedSize()
                .padding(.trailing, 8)
                .accessibilityLabel("Step \(model.progress)")
                .accessibilityIdentifier("walkthrough.progress")
            step("arrow.left", "Previous step", filled: false, enabled: !model.isFirst) { model.previous() }
            step("arrow.right", "Next step", filled: true, enabled: !model.isLast) { model.next() }
                .padding(.leading, -2)
            Button { model.onEnd() } label: {
                Text("esc")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.secondary))
                    .frame(width: 44, height: 34)
                    .contentShape(Rectangle())
                    .ctxFocusRing(radius: CtxMetrics.buttonRadius)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 8)
            .accessibilityLabel("Close walkthrough")
            .accessibilityIdentifier("walkthrough.close")
        }
    }

    private func step(_ sign: String, _ label: String, filled: Bool, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sign)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.ctx(filled ? .deep : .text))
                .frame(width: 40, height: 34)
                .background(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous).fill(filled ? Color.ctx(.text) : .clear))
                .overlay(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
                    .strokeBorder(filled ? Color.ctx(.text) : Color.ctx(.faint), lineWidth: 1))
                .contentShape(Rectangle())
                .ctxFocusRing(radius: CtxMetrics.buttonRadius)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

// MARK: - One pane

private struct WalkthroughPaneView: View {
    let pane: Walkthrough.Pane
    let content: WalkthroughContent?
    let caption: String?
    /// It reaches the bottom of the window, where the pill is.
    let isAtFoot: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 36) {
                Text(name)
                    .foregroundStyle(Color.ctx(.secondary))
                    .truncationMode(.middle)
                if let filter = pane.filter {
                    Text(TableNames.shown(filter.words))
                        .foregroundStyle(Color.ctx(.accent))
                        .accessibilityLabel("Filter: \(filter.words)")
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, WalkthroughLook.nameInset)
            .padding(.top, WalkthroughLook.nameTop)
            shown
            if let caption {
                Text(caption)
                    .font(.system(size: 18))
                    .lineSpacing(7)
                    .foregroundStyle(Color.ctx(.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, WalkthroughLook.pictureInset)
                    .padding(.top, 28)
                    .padding(.bottom, WalkthroughLook.foot)
                    .layoutPriority(1)
                    .accessibilityIdentifier("walkthrough.caption")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }

    private var name: String {
        var name = TableNames.shown((pane.path as NSString).lastPathComponent)
        for ending in [".excalidraw.md", ".excalidraw", ".md"] where name.lowercased().hasSuffix(ending) {
            name = String(name.dropLast(ending.count))
            break
        }
        return pane.page.map { "\(name), page \($0)" } ?? name
    }

    private var region: Walkthrough.Region? { if case .region(let region)? = pane.point { region } else { nil } }

    @ViewBuilder
    private var shown: some View {
        switch content {
        case nil: Waiting()
        case .picture(let picture)?:
            PointedPicture(picture: picture, name: name, region: region, zoom: pane.zoom ?? 1)
                .padding(.horizontal, WalkthroughLook.pictureInset)
                .padding(.top, 30)
        case .board(let file)?:
            PointedBoard(file: file, name: name, shape: { if case .shape(let id)? = pane.point { id } else { nil } }(), zoom: pane.zoom ?? 1)
                .padding(.top, 8)
        case .table(let table)?:
            PointedTable(table: table, foot: isAtFoot && caption == nil ? WalkthroughLook.foot : 12)
                .padding(.top, 14)
        case .words(let words, let isCode)?:
            ScrollView {
                Text(words)
                    .font(isCode ? .system(size: 14, design: .monospaced) : .system(size: 16))
                    .lineSpacing(isCode ? 3 : 6)
                    .foregroundStyle(Color.ctx(.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, WalkthroughLook.pictureInset)
                    .padding(.bottom, isAtFoot && caption == nil ? WalkthroughLook.foot : 12)
            }
            .padding(.top, 20)
        case .word(let file)?:
            if let preview = QuickLookRepresentable(file: file) {
                preview.accessibilityLabel("Preview of \(name)").padding(.top, 12)
            } else {
                Sentence(text: "This file can’t be shown here.")
            }
        case .sentence(let sentence)?:
            Sentence(text: sentence)
        }
    }

    private struct Sentence: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(Color.ctx(.secondary))
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Says nothing for a moment, so quick files don't flash a message.
    private struct Waiting: View {
        @State private var isSlow = false

        var body: some View {
            Sentence(text: isSlow ? "Context is reading this file." : " ")
                .task { if (try? await Task.sleep(for: .milliseconds(700))) != nil { isSlow = true } }
        }
    }
}

// MARK: - A picture or a page

private struct PointedPicture: View {
    let picture: PagePicture
    let name: String
    let region: Walkthrough.Region?
    let zoom: Double

    var body: some View {
        let size = CGSize(width: picture.image.width, height: picture.image.height)
        Image(decorative: picture.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .overlay { if let region { mark(region) } }
            .modifier(Closer(zoom: zoom, region: region))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .aspectRatio(size, contentMode: .fit)
            .accessibilityElement()
            .accessibilityLabel(name + (region == nil ? "" : ", one part marked"))
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("walkthrough.picture")
    }

    private func mark(_ region: Walkthrough.Region) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: 5 / zoom)
                .strokeBorder(WalkthroughLook.pointer, lineWidth: WalkthroughLook.pointerLine / zoom)
                .frame(width: region.width * proxy.size.width, height: region.height * proxy.size.height)
                .offset(x: region.x * proxy.size.width, y: region.y * proxy.size.height)
        }
        .accessibilityHidden(true)
    }

    /// Larger, with what is marked as near the middle as the edges allow.
    private struct Closer: ViewModifier {
        let zoom: Double
        let region: Walkthrough.Region?

        func body(content: Content) -> some View {
            content.scaleEffect(zoom, anchor: UnitPoint(
                x: Self.anchor(region.map { $0.x + $0.width / 2 } ?? 0.5, zoom),
                y: Self.anchor(region.map { $0.y + $0.height / 2 } ?? 0.5, zoom)))
        }

        private static func anchor(_ middle: Double, _ zoom: Double) -> Double {
            WalkthroughView.anchor(middle, zoom: zoom)
        }
    }
}

extension WalkthroughView {
    /// The point that must stay still for `middle` to come to the middle when
    /// something is drawn `zoom` times as large, kept so no edge comes in view.
    static func anchor(_ middle: Double, zoom: Double) -> Double {
        guard zoom > 1 else { return 0.5 }
        return min(max((zoom * middle - 0.5) / (zoom - 1), 0), 1)
    }
}

// MARK: - A board

private struct PointedBoard: View {
    let file: BoardFile
    let name: String
    let shape: String?
    let zoom: Double
    @State private var isMissing = false

    var body: some View {
        BoardStill(file: file, shape: shape, zoom: zoom, isMissing: $isMissing)
            .overlay(alignment: .bottomLeading) {
                if isMissing {
                    Text("The shape to point at isn’t on this board.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.ctx(.secondary))
                        .padding(WalkthroughLook.nameInset)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(name + (shape == nil || isMissing ? "" : ", one shape marked"))
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("walkthrough.board")
    }
}

private struct BoardStill: NSViewRepresentable {
    let file: BoardFile
    let shape: String?
    let zoom: Double
    @Binding var isMissing: Bool

    func makeNSView(context: Context) -> BoardStillView {
        let view = BoardStillView(file: file, shape: shape, zoom: zoom)
        if shape != nil, view.marked == nil { DispatchQueue.main.async { isMissing = true } }
        return view
    }

    func updateNSView(_ view: BoardStillView, context: Context) { view.needsDisplay = true }
}

/// A board as the whiteboard draws it, all of it in sight and nothing to click.
@MainActor
final class BoardStillView: NSView {
    private let editor: BoardEditor
    private let painter = WhiteboardPainter()
    private let zoom: Double
    /// The box of the shape to point at, in board coordinates.
    let marked: Rect2D?
    private var themeWatch: WhiteboardThemeWatch?

    init(file: BoardFile, shape: String?, zoom: Double) {
        let editor = BoardEditor(file: file)
        self.editor = editor
        self.zoom = zoom
        marked = shape.flatMap { id in
            guard editor.visibleElements.contains(where: { $0.id == id }) else { return nil }
            return editor.bounds(of: id)
        }
        super.init(frame: .zero)
        themeWatch = WhiteboardThemeWatch { [weak self] in self?.needsDisplay = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    private var drawing: Rect2D? {
        let boxes = editor.visibleElements.compactMap { editor.bounds(of: $0.id) }
        guard let first = boxes.first else { return nil }
        let (minX, minY) = boxes.reduce((first.minX, first.minY)) { (min($0.0, $1.minX), min($0.1, $1.minY)) }
        let (maxX, maxY) = boxes.reduce((first.maxX, first.maxY)) { (max($0.0, $1.maxX), max($0.1, $1.maxY)) }
        return Rect2D(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func look(at size: CGSize) {
        guard let drawing else { return }
        var camera = Camera2D()
        let screen = Point2D(x: size.width, y: size.height)
        camera.fit(drawing, in: screen, padding: 34)
        // A drawing of two small shapes is not blown up.
        let scale = min(camera.zoom, 1.5) * zoom
        let middle = zoom > 1 ? (marked ?? drawing).center : drawing.center
        editor.camera = Camera2D(
            offset: Point2D(x: size.width / 2 - middle.x * scale, y: size.height / 2 - middle.y * scale), zoom: scale)
    }

    /// Where the mark is drawn, in this view.
    var mark: NSRect? {
        look(at: bounds.size)
        return marked.map { box in
            let corner = editor.camera.worldToScreen(x: box.minX, y: box.minY), zoom = editor.camera.zoom
            return NSRect(x: corner.x, y: corner.y, width: box.width * zoom, height: box.height * zoom).insetBy(dx: -7, dy: -7)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1, bounds.height > 1, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let mark = mark
        painter.follow(effectiveAppearance)
        painter.draw(editor, in: ctx, size: bounds.size)
        guard let mark else { return }
        NSColor(WalkthroughLook.pointer).setStroke()
        let path = NSBezierPath(roundedRect: mark, xRadius: 8, yRadius: 8)
        path.lineWidth = WalkthroughLook.pointerLine
        path.stroke()
    }
}

// MARK: - A table

private struct PointedTable: View {
    let table: WalkthroughTable
    let foot: CGFloat

    private static let edge: CGFloat = 30

    var body: some View {
        GeometryReader { proxy in
            let room = proxy.size.width - Self.edge * 2
            let width = max(120, room / CGFloat(max(1, table.columns.count)))
            ScrollViewReader { scroll in
                ScrollView(width * CGFloat(table.columns.count) > room + 1 ? [.vertical, .horizontal] : .vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(table.rows.indices, id: \.self) { row(at: $0, width: width).id($0) }
                        if let remark = table.remark {
                            Text(remark)
                                .font(.system(size: 13))
                                .foregroundStyle(Color.ctx(.secondary))
                                .padding(.horizontal, Self.edge)
                                .padding(.top, 12)
                        }
                    }
                    .padding(.bottom, foot)
                }
                .onAppear { if let marked = table.marked, marked > 2 { scroll.scrollTo(marked, anchor: .center) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
        .accessibilityIdentifier("walkthrough.table")
    }

    private func row(at index: Int, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(table.columns.indices, id: \.self) { column in
                let cells = table.rows[index]
                Text(cells.indices.contains(column) ? cells[column].displayText : "")
                    .font(.system(size: 16, design: table.monospaced.contains(column) || table.columns[column].isNumericType ? .monospaced : .default))
                    .foregroundStyle(Color.ctx(.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.trailing, 12)
                    .frame(width: width, alignment: .leading)
            }
        }
        .padding(.horizontal, Self.edge)
        .frame(height: WalkthroughLook.row)
        .background {
            if index == table.marked { WalkthroughLook.pointer.opacity(0.16).padding(.horizontal, 9) }
        }
        .accessibilityElement()
        .accessibilityLabel(spoken(index))
        .accessibilityAddTraits(index == table.marked ? .isSelected : [])
    }

    private func spoken(_ index: Int) -> String {
        zip(table.columns, table.rows[index]).map { "\($0.shownName) \($1.displayText)" }.joined(separator: ", ")
    }
}
