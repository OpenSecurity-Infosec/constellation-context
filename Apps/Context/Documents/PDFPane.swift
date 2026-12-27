import ContextDocuments
import ContextDomain
import SwiftUI

/// A PDF, page under page, with the passages a person can leave out, as in
/// `canvas/Pdf.dc.html`.
///
/// The app never opens the file. It shows pictures from the helper, so
/// nothing in the file can act here (ADR-0003). Values and closures in: the
/// host passes what `DocumentRegistry.open` and `ReaderHelper` gave it. If
/// either fails, the host shows the file's name, kind, size and the error's
/// sentence instead of this pane.
struct PDFPane: View {
    let title: String
    let passages: [Passage]
    let leftOutIDs: Set<String>
    /// A page number from 1 and the longest side in pixels.
    let loadPage: (Int, Int) async throws -> PagePicture
    let onOpenLink: (URL) -> Void
    let onToggleLeaveOut: (Passage) -> Void

    private let pageSizes: [CGSize]
    private let byPage: [Int: [Passage]]
    /// The Library's side panel shares it.
    private let selection: PassageSelection
    private let place: PagePlace

    @State private var position = ScrollPosition()
    /// What is shown, in the scroll view's own coordinates.
    @State private var shown = CGRect.zero
    /// What is in the middle, on whatever page and at whatever size.
    @State private var middle = Middle()
    /// Where the pane was told to go. Until it is there, what it reports is
    /// the old place on pages of a new size.
    @State private var goingTo: (point: CGPoint, until: ContinuousClock.Instant)?
    @State private var tries = 0
    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0
    @FocusState private var isFocused: Bool

    /// `pageSizes` in points, for every page. `onToggleLeaveOut` saves
    /// `Passage.mark`, not the id.
    init(
        title: String, pageSizes: [CGSize], passages: PagePassages, leftOutIDs: Set<String>, selection: PassageSelection,
        place: PagePlace = PagePlace(), loadPage: @escaping (Int, Int) async throws -> PagePicture, onOpenLink: @escaping (URL) -> Void,
        onToggleLeaveOut: @escaping (Passage) -> Void
    ) {
        (self.title, self.pageSizes, self.passages, self.leftOutIDs) = (title, pageSizes, passages.all, leftOutIDs)
        (self.loadPage, self.onOpenLink, self.onToggleLeaveOut) = (loadPage, onOpenLink, onToggleLeaveOut)
        (byPage, self.selection, self.place) = (passages.byPage, selection, place)
    }

    var body: some View {
        GeometryReader { proxy in
            // The screen has 80 points of room beside a 560 point page.
            let widest = max(1, pageSizes.map(\.width).max() ?? 1)
            let stack = PageStack(pageSizes, scale: min(proxy.size.width * 0.78, 900) * zoom * pinch / widest)
            ScrollView(zoom * pinch > 1 ? [.vertical, .horizontal] : .vertical) {
                ZStack(alignment: .top) {
                    Color.clear
                    // Only the pages in sight and one on either side.
                    ForEach(stack.numbers(from: shown.minY, to: max(shown.maxY, proxy.size.height)), id: \.self) { number in
                        PDFPageView(
                            number: number, size: stack.frames[number - 1].size, passages: byPage[number] ?? [],
                            leftOutIDs: leftOutIDs, selected: selection.id,
                            load: loadPage, onOpenLink: onOpenLink, onToggleLeaveOut: onToggleLeaveOut)
                        .offset(y: stack.frames[number - 1].minY)
                    }
                }
                .frame(width: max(proxy.size.width, widest * stack.scale), height: stack.height, alignment: .top)
            }
            .scrollPosition($position)
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onScrollGeometryChange(for: Reported.self) { Reported(shown: $0.visibleRect, height: $0.contentSize.height) } action: { _, now in
                shown = now.shown
                // Pages of a new size, still at the old place: `keepPlace` is next.
                if middle.scale > 0, middle.scale != stack.scale { return }
                if let goingTo, abs(now.shown.minY - goingTo.point.y) > 1, ContinuousClock.now < goingTo.until {
                    // It couldn't go below the pages as they were. Again, now
                    // that they are longer.
                    tries += 1
                    // The same place again would be no change to the scroll view.
                    let point = CGPoint(x: goingTo.point.x, y: goingTo.point.y - CGFloat(tries % 5 + 1) * 0.1)
                    Task { position.scrollTo(point: point) }
                    return
                }
                goingTo = nil
                noteMiddle(in: stack)
            }
            .onChange(of: stack.scale) { old, new in keepPlace(in: stack, by: new / old) }
            .onChange(of: Seen(shown: shown, scale: stack.scale, width: proxy.size.width), initial: true) {
                place.moved(stack, shown: shown, width: max(proxy.size.width, widest * stack.scale))
            }
            .onChange(of: place.wanted, initial: true) {
                guard let number = place.wanted else { return }
                place.wanted = nil
                showPage(number, in: stack)
            }
            .overlay { if let ground = place.ground { LassoLayerView(ground: ground).id(ObjectIdentifier(ground)) } }
            .onChange(of: place.ground == nil) { if place.ground == nil { isFocused = true } }
            .overlay(alignment: .bottom) { pageNumber(stack.number(at: shown.midY)).padding(.bottom, 20) }
            .onKeyPress(keys: [.pageDown, .pageUp, .rightArrow, .leftArrow, .home, .end]) { press in
                let page = stack.number(at: shown.midY)
                switch press.key {
                // A little of what was shown stays in sight.
                case .pageDown: scroll(to: shown.minY + shown.height - 40, in: stack)
                case .pageUp: scroll(to: shown.minY - shown.height + 40, in: stack)
                case .rightArrow: showPage(page + 1, in: stack)
                case .leftArrow: showPage(page - 1, in: stack)
                case .home: scroll(to: 0, in: stack)
                default: scroll(to: stack.height, in: stack)
                }
                return .handled
            }
            .onChange(of: selection.id) {
                guard let area = passages.first(where: { $0.id == selection.id })?.areas.first,
                      stack.frames.indices.contains(area.page - 1) else { return }
                let rect = DocumentPaneLayout.rect(for: area, in: stack.frames[area.page - 1])
                if rect.minY < shown.minY || rect.maxY > shown.maxY { scroll(to: rect.midY - shown.height / 2, in: stack) }
            }
        }
        .background(Color.ctxEditorBackground)
        .gesture(MagnifyGesture().updating($pinch) { value, pinch, _ in pinch = value.magnification }
            .onEnded { setZoom(zoom * $0.magnification) })
        .background { zoomKeys }
        .marksPassagesWithKeys(passages, selection: selection, toggle: onToggleLeaveOut)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private struct Seen: Equatable {
        let shown: CGRect
        let scale: CGFloat
        let width: CGFloat
    }

    /// Also notes the new place at once, so the next key counts from there.
    private func scroll(to y: CGFloat, in stack: PageStack) {
        go(to: CGPoint(x: shown.minX, y: min(max(y, 0), max(0, stack.height - shown.height))))
        noteMiddle(in: stack)
    }

    private func go(to point: CGPoint) {
        goingTo = abs(point.y - shown.minY) > 1 ? (point, ContinuousClock.now + .seconds(1)) : nil
        shown.origin = point
        position.scrollTo(point: point)
    }

    private struct Reported: Equatable {
        let shown: CGRect
        let height: CGFloat
    }

    private struct Middle {
        var page = 0
        /// From the top of that page, in its own points.
        var y: CGFloat = 0
        /// The size the pages had then. Nothing is known before the first.
        var scale: CGFloat = 0
    }

    private func noteMiddle(in stack: PageStack) {
        guard !stack.frames.isEmpty, stack.scale > 0 else { return }
        let page = stack.number(at: shown.midY) - 1
        middle = Middle(page: page, y: (shown.midY - stack.frames[page].minY) / stack.scale, scale: stack.scale)
    }

    private func showPage(_ number: Int, in stack: PageStack) {
        guard stack.frames.indices.contains(number - 1) else { return }
        let page = stack.frames[number - 1]
        // A page that fits is centered, of a longer one the top is shown.
        scroll(to: page.height < shown.height ? page.midY - shown.height / 2 : page.minY - PageStack.gap, in: stack)
    }

    /// Zooming keeps what is in the middle there, and so does a pane that gets
    /// another width, which happens in many small steps.
    private func keepPlace(in new: PageStack, by factor: CGFloat) {
        guard new.frames.indices.contains(middle.page) else { return }
        middle.scale = new.scale
        let y = new.frames[middle.page].minY + middle.y * new.scale - shown.height / 2
        go(to: CGPoint(x: max(0, shown.midX * factor - shown.width / 2), y: min(max(y, 0), max(0, new.height - shown.height))))
    }

    private func pageNumber(_ number: Int) -> some View {
        Text("Page \(number) of \(pageSizes.count)")
            .font(.system(size: 14))
            .monospacedDigit()
            .foregroundStyle(Color(nsColor: ContextTheme.ink))
            .frame(minWidth: 120)
            .frame(height: 34)
            .padding(.horizontal, 15)
            .background(Color.ctxPanelBackground, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.18)))
            .allowsHitTesting(false)
    }

    private var zoomKeys: some View {
        Group {
            Button("Zoom In") { setZoom(zoom * 1.25) }.keyboardShortcut("+")
            Button("Zoom Out") { setZoom(zoom / 1.25) }.keyboardShortcut("-")
            Button("Actual Size") { setZoom(1) }.keyboardShortcut("0")
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func setZoom(_ new: Double) { zoom = min(max(new, 0.5), 4) }
}

/// Where every page sits. The sizes are known, so nothing is guessed while
/// scrolling, and page 4,000 is as easy to find as page 1.
struct PageStack {
    /// Between two pages.
    static let gap: CGFloat = 24

    let scale: CGFloat
    /// From the top of the first page's margin. Only y and the size count.
    let frames: [CGRect]
    let height: CGFloat

    init(_ sizes: [CGSize], scale: CGFloat) {
        var y: CGFloat = 64
        self.scale = scale
        frames = sizes.map { size in
            defer { y += size.height * scale + Self.gap }
            return CGRect(x: 0, y: y, width: size.width * scale, height: size.height * scale)
        }
        height = y + 64 - Self.gap
    }

    /// The page at this height, or the nearest one. Counted from 1.
    func number(at y: CGFloat) -> Int {
        var (low, high) = (0, frames.count)
        while low < high {
            let middle = (low + high) / 2
            if frames[middle].maxY + 8 < y { low = middle + 1 } else { high = middle }
        }
        return min(low + 1, max(1, frames.count))
    }

    /// The pages between two heights and one more on either side.
    func numbers(from top: CGFloat, to bottom: CGFloat) -> [Int] {
        frames.isEmpty ? [] : Array(max(1, number(at: top) - 1)...min(frames.count, number(at: bottom) + 1))
    }
}

private struct PDFPageView: View {
    let number: Int
    let size: CGSize
    let passages: [Passage]
    let leftOutIDs: Set<String>
    let selected: String?
    let load: (Int, Int) async throws -> PagePicture
    let onOpenLink: (URL) -> Void
    let onToggleLeaveOut: (Passage) -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var picture: PagePicture?
    @State private var problem: String?

    private var pixels: Int { Int((max(size.width, size.height) * displayScale).rounded(.up)) }

    var body: some View {
        ZStack {
            Color.white
            if let picture {
                MarkablePage(
                    picture: picture, number: number, size: size, passages: passages, leftOutIDs: leftOutIDs,
                    selected: selected, onOpenLink: onOpenLink, onToggleLeaveOut: onToggleLeaveOut)
            } else if let problem {
                // No picture, so nothing to mark on it.
                Text(problem).font(.system(size: 13)).foregroundStyle(.gray).padding(24)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: pixels) {
            // Pages that only fly past, and sizes on the way to another,
            // aren't worth a drawing.
            guard (try? await Task.sleep(for: .milliseconds(80))) != nil else { return }
            do {
                picture = try await load(number, min(pixels, PagePicture.maxLongSide))
                problem = nil
            } catch is CancellationError {} catch {
                guard picture == nil else { return }
                problem = (error as? VisualDocumentError)?.message ?? (error as? DocumentError)?.message
                    ?? VisualDocumentError.helperFailed.message
            }
        }
    }
}
