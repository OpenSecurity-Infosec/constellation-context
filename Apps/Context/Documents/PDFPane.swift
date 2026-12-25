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
/// sentence instead of this pane. No window hosts it yet.
struct PDFPane: View {
    let title: String
    /// In points, for every page.
    let pageSizes: [CGSize]
    let passages: [Passage]
    let leftOutIDs: Set<String>
    /// A page number from 1 and the longest side in pixels.
    let loadPage: (Int, Int) async throws -> PagePicture
    let onOpenLink: (URL) -> Void
    /// Save `Passage.mark`, not the id.
    let onToggleLeaveOut: (Passage) -> Void

    @State private var current: Int? = 1
    @State private var zoom = 1.0
    @State private var selected: String?
    @GestureState private var pinch = 1.0
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { proxy in
            let widest = max(1, pageSizes.map(\.width).max() ?? 1)
            // The screen has 80 points of room beside a 560 point page.
            let scale = min(proxy.size.width * 0.78, 900) * zoom * pinch / widest
            ScrollView(zoom * pinch > 1 ? [.vertical, .horizontal] : .vertical) {
                LazyVStack(spacing: 16) {
                    ForEach(Array(pageSizes.enumerated()), id: \.offset) { index, size in
                        PDFPageView(
                            number: index + 1, size: CGSize(width: size.width * scale, height: size.height * scale),
                            passages: byPage[index + 1] ?? [], leftOutIDs: leftOutIDs, selected: selected,
                            load: loadPage, onOpenLink: onOpenLink, onToggleLeaveOut: onToggleLeaveOut)
                        .id(index + 1)
                    }
                }
                .scrollTargetLayout()
                .frame(minWidth: proxy.size.width)
                .padding(.top, 64)
                .padding(.bottom, 64)
            }
            .scrollPosition(id: $current, anchor: .center)
            .overlay(alignment: .bottom) { pageNumber.padding(.bottom, 20) }
        }
        .background(Color.ctxEditorBackground)
        .gesture(MagnifyGesture().updating($pinch) { value, pinch, _ in pinch = value.magnification }
            .onEnded { setZoom(zoom * $0.magnification) })
        .background { zoomKeys }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(keys: [.pageDown, .pageUp, .rightArrow, .leftArrow, .home, .end]) { press in
            switch press.key {
            case .home: current = 1
            case .end: current = pageSizes.count
            default:
                let step = press.key == .pageDown || press.key == .rightArrow ? 1 : -1
                current = min(max((current ?? 1) + step, 1), pageSizes.count)
            }
            return .handled
        }
        .marksPassagesWithKeys(passages, selected: $selected, toggle: onToggleLeaveOut)
        .onChange(of: selected) {
            if let page = passages.first(where: { $0.id == selected })?.areas.first?.page { current = page }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var byPage: [Int: [Passage]] {
        passages.reduce(into: [:]) { pages, passage in
            for page in Set(passage.areas.map(\.page)) { pages[page, default: []].append(passage) }
        }
    }

    private var pageNumber: some View {
        Text("Page \(current ?? 1) of \(pageSizes.count)")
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
        // A long file would otherwise keep every page it ever showed.
        .onDisappear { picture = nil }
    }
}
