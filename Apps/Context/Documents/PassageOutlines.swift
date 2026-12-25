import ContextDocuments
import ContextDomain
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

    /// Around everything the passage has on this page. Nil if that is nothing.
    static func outline(of passage: Passage, page: Int, size: CGSize) -> CGRect? {
        let rects = passage.areas.filter { $0.page == page }.map { rect(for: $0, in: CGRect(origin: .zero, size: size)) }
        return rects.isEmpty ? nil : rects.reduce(CGRect.null) { $0.union($1) }
    }
}

/// A page and, on top of it, one button for each passage and web link. The
/// outlines are part of the page, so they can't end up on another one.
struct MarkablePage: View {
    let picture: PagePicture
    let number: Int
    let size: CGSize
    let passages: [Passage]
    let leftOutIDs: Set<String>
    let selected: String?
    let onOpenLink: (URL) -> Void
    let onToggleLeaveOut: (Passage) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: picture.image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
            ForEach(passages) { passage in
                if let rect = DocumentPaneLayout.outline(of: passage, page: number, size: size) {
                    PassageOutline(
                        passage: passage, isLeftOut: leftOutIDs.contains(passage.id), isSelected: selected == passage.id
                    ) { onToggleLeaveOut(passage) }
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            ForEach(Array(picture.links.enumerated()), id: \.offset) { _, link in
                let rect = DocumentPaneLayout.rect(for: link.area, in: CGRect(origin: .zero, size: size))
                Button { onOpenLink(link.url) } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(link.url.absoluteString)
                    .accessibilityLabel("Link to \(link.url.absoluteString)")
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

private struct PassageOutline: View {
    let passage: Passage
    let isLeftOut: Bool
    let isSelected: Bool
    let onToggle: () -> Void
    @State private var isHovered = false

    /// A place where the page looks empty but holds words. The person can't
    /// know that without a sign.
    private var isHidden: Bool { passage.id.hasPrefix("h") }

    var body: some View {
        Button(action: onToggle) {
            // Drawn a little outside the words. The part that takes the click
            // is not, so it never covers the next passage.
            Color.clear.contentShape(Rectangle()).overlay {
                RoundedRectangle(cornerRadius: 4)
                    .fill(isLeftOut ? Color(red: 0.59, green: 0.6, blue: 0.67).opacity(0.28) : .clear)
                    .strokeBorder(line, style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: isLeftOut ? [4, 3] : isHidden ? [1, 3] : []))
                    .padding(-6)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isHidden ? passage.text : "")
        .accessibilityLabel("\(passage.place): \(passage.text)")
        .accessibilityValue(isLeftOut ? "Left out" : "Included")
        .accessibilityHint(isLeftOut ? "Puts it back" : "Leaves it out")
    }

    /// The page is white in both appearances, so these don't change.
    private var line: Color {
        if isSelected { return .ctxAccent }
        let gray = Color(red: 0.55, green: 0.56, blue: 0.65)
        return isLeftOut || isHidden ? gray : isHovered ? gray.opacity(0.5) : .clear
    }
}

/// The passage the keys are on. An object, not `@State`: that still reads the
/// old value when two keys come in the same moment, and Space would then
/// change the wrong passage.
@MainActor @Observable final class PassageSelection {
    var id: String?
}

extension View {
    /// Up and down go from passage to passage, Space or Return leaves one out
    /// or puts it back.
    func marksPassagesWithKeys(_ passages: [Passage], selection: PassageSelection, toggle: @escaping (Passage) -> Void) -> some View {
        onKeyPress(keys: [.upArrow, .downArrow, .space, .return]) { press in
            let at = passages.firstIndex { $0.id == selection.id }
            if press.key == .space || press.key == .return {
                guard let at else { return .ignored }
                toggle(passages[at])
                return .handled
            }
            guard !passages.isEmpty else { return .ignored }
            let step = press.key == .downArrow ? 1 : -1
            let next = at.map { min(max($0 + step, 0), passages.count - 1) } ?? (step > 0 ? 0 : passages.count - 1)
            selection.id = passages[next].id
            return .handled
        }
    }
}
