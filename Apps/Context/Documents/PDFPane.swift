import AppKit
import ContextDomain
import PDFKit
import SwiftUI

/// Pure geometry the document panes share: where a page fitted into a
/// pane sits, and where a passage area lands inside it.
enum DocumentPaneLayout {
    static func fittedRect(in container: CGSize, pageSize: CGSize) -> CGRect {
        guard container.width > 0, container.height > 0 else { return .zero }
        guard pageSize.width > 0, pageSize.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / pageSize.width, container.height / pageSize.height)
        let width = pageSize.width * scale
        let height = pageSize.height * scale
        return CGRect(x: (container.width - width) / 2, y: (container.height - height) / 2, width: width, height: height)
    }

    static func rect(for area: PassageArea, in fitted: CGRect) -> CGRect {
        CGRect(
            x: fitted.minX + area.x * fitted.width,
            y: fitted.minY + area.y * fitted.height,
            width: area.width * fitted.width,
            height: area.height * fitted.height
        )
    }
}

/// The tappable outlines a person uses to leave a passage out, drawn over
/// the page at `fitted`. A left-out passage is dashed, as on the screen.
struct PassageOverlayRects: View {
    let fitted: CGRect
    let passages: [Passage]
    let leftOutIDs: Set<String>
    let onToggleLeaveOut: (String) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(passages, id: \.id) { passage in
                ForEach(Array(passage.areas.enumerated()), id: \.offset) { _, area in
                    PassageRectView(
                        rect: DocumentPaneLayout.rect(for: area, in: fitted),
                        fitted: fitted,
                        leftOut: leftOutIDs.contains(passage.id),
                        accessibilityText: "\(passage.place): \(passage.text)",
                        onToggle: { onToggleLeaveOut(passage.id) }
                    )
                }
            }
        }
        .frame(width: fitted.width, height: fitted.height, alignment: .topLeading)
    }
}

/// A PDF page with its page count, zoom and leave-out outlines, matching
/// `canvas/Pdf.dc.html`. Values and closures in: the host passes the file
/// URL (PDFKit's own document is the only disk access a view makes here),
/// the crop-box size of each page in points, the passages for the whole
/// file, the left-out ids, and what a tap on an outline does. No window
/// hosts this yet; see the C18 report for the exact host wiring.
struct PDFPane: View {
    let title: String
    let documentURL: URL
    let pageSizes: [CGSize]
    let passages: [Passage]
    let leftOutIDs: Set<String>
    let onToggleLeaveOut: (String) -> Void

    @State private var currentPage = 1
    @State private var zoom: CGFloat = 1
    /// The current page's crop box in PDFView bounds coordinates
    /// (bottom-left origin), reported by PDFKit's own conversion. The
    /// PDFView insets and centres the page inside its bounds, so the
    /// fitted rect alone would put the outlines a few points off the
    /// words at any zoom.
    @State private var pageRectInView: CGRect = .zero

    private var pageCount: Int { max(1, pageSizes.count) }
    private var currentPageSize: CGSize {
        pageSizes.indices.contains(currentPage - 1) ? pageSizes[currentPage - 1] : CGSize(width: 612, height: 792)
    }
    private var currentPassages: [Passage] {
        passages.filter { passage in
            passage.areas.contains { $0.page == currentPage } || passage.areas.isEmpty && passage.place == "Page \(currentPage)"
        }
    }

    /// The page's rect in pane coordinates (top-left) inside `bounds`,
    /// when PDFKit has reported it; otherwise `bounds` itself.
    private func overlayFitted(in bounds: CGRect) -> CGRect {
        guard pageRectInView.width > 0, pageRectInView.height > 0 else { return bounds }
        return CGRect(
            x: bounds.minX + pageRectInView.minX,
            y: bounds.minY + bounds.height - pageRectInView.maxY,
            width: pageRectInView.width,
            height: pageRectInView.height
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let fitted = DocumentPaneLayout.fittedRect(in: proxy.size, pageSize: currentPageSize)
            let zoomedFitted = CGRect(
                origin: .zero,
                size: CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
            )
            ZStack(alignment: .bottom) {
                // No ScrollView at fit-to-pane zoom: PDFKit's own scroll
                // view draws blank when nested inside SwiftUI's. The
                // scroll view is only for zoomed-in sizes.
                if zoom <= 1 {
                    ZStack(alignment: .topLeading) {
                        PDFDocumentView(documentURL: documentURL, pageIndex: currentPage - 1, pageRect: $pageRectInView)
                            .frame(width: fitted.width, height: fitted.height)
                            .offset(x: fitted.minX, y: fitted.minY)
                        PassageOverlayRects(
                            fitted: overlayFitted(in: fitted),
                            passages: currentPassages,
                            leftOutIDs: leftOutIDs,
                            onToggleLeaveOut: onToggleLeaveOut
                        )
                        .offset(x: overlayFitted(in: fitted).minX, y: overlayFitted(in: fitted).minY)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .accessibilityLabel("\(title), page \(currentPage) of \(pageCount)")
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        ZStack(alignment: .topLeading) {
                            PDFDocumentView(documentURL: documentURL, pageIndex: currentPage - 1, pageRect: $pageRectInView)
                                .frame(width: zoomedFitted.width, height: zoomedFitted.height)
                            PassageOverlayRects(
                                fitted: overlayFitted(in: zoomedFitted),
                                passages: currentPassages,
                                leftOutIDs: leftOutIDs,
                                onToggleLeaveOut: onToggleLeaveOut
                            )
                            .offset(x: overlayFitted(in: zoomedFitted).minX, y: overlayFitted(in: zoomedFitted).minY)
                        }
                        .frame(width: zoomedFitted.width, height: zoomedFitted.height, alignment: .topLeading)
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .accessibilityLabel("\(title), page \(currentPage) of \(pageCount)")
                }

                HStack(spacing: 12) {
                    Button {
                        zoom = max(1, zoom * 0.8)
                    } label: { Image(systemName: "minus") }
                    .buttonStyle(.plain)
                    .disabled(zoom <= 1)
                    .accessibilityLabel("Zoom out")

                    Text("Page \(currentPage) of \(pageCount)")
                        .font(.system(size: 13))

                    Button {
                        currentPage = max(1, currentPage - 1)
                    } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .disabled(currentPage <= 1)
                    .accessibilityLabel("Previous page")

                    Button {
                        currentPage = min(pageCount, currentPage + 1)
                    } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain)
                    .disabled(currentPage >= pageCount)
                    .accessibilityLabel("Next page")

                    Button {
                        zoom = min(4, zoom * 1.25)
                    } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Zoom in")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.18)))
                .padding(.bottom, 12)
            }
        }
    }
}

private struct PassageRectView: View {
    let rect: CGRect
    let fitted: CGRect
    let leftOut: Bool
    let accessibilityText: String
    let onToggle: () -> Void

    var body: some View {
        let fill: Color = leftOut ? Color.ctxAccent.opacity(0.22) : Color.clear
        let stroke: Color = leftOut ? Color.primary.opacity(0.75) : Color.clear
        let shape = RoundedRectangle(cornerRadius: 4)
        return shape
            .fill(fill)
            .overlay(shape.strokeBorder(stroke, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX - fitted.minX, y: rect.minY - fitted.minY)
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }
            .accessibilityLabel(accessibilityText)
            .accessibilityHint(leftOut ? "Included again" : "Leave this out")
    }
}

private struct PDFDocumentView: NSViewRepresentable {
    let documentURL: URL
    let pageIndex: Int
    @Binding var pageRect: CGRect

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.autoScales = true
        view.backgroundColor = .clear
        view.document = PDFDocument(url: documentURL)
        if pageIndex > 0, let page = view.document?.page(at: pageIndex) { view.go(to: page) }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != documentURL {
            view.document = PDFDocument(url: documentURL)
        }
        if let document = view.document, let currentPage = view.currentPage,
           document.index(for: currentPage) != pageIndex,
           let page = document.page(at: pageIndex) {
            view.go(to: page)
        }
        // Report where the page actually sits inside the PDFView, so the
        // leave-out outlines land on the words PDFKit drew.
        if let page = view.document?.page(at: pageIndex) {
            let rect = view.convert(page.bounds(for: .cropBox), from: page)
            if rect != pageRect, rect.width > 0, rect.height > 0 {
                DispatchQueue.main.async { pageRect = rect }
            }
        }
    }
}
