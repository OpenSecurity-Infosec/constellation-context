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

    /// One follows the other as lines of a text do: under it, and no further
    /// away than a line is high. A picture between two parts keeps them apart.
    private static func follows(_ next: CGRect, _ last: CGRect, line: CGFloat) -> Bool {
        next.minY > last.minY && next.minY - last.maxY < line * 1.2 && next.minX < last.maxX && next.maxX > last.minX
    }

    /// The parts of a page that are left out, one box for those that follow
    /// each other, such as a heading and what is under it. As wide as the
    /// column where nothing else is in the way.
    static func leftOutBoxes(_ passages: [Passage], leftOut: Set<String>, page: Int, size: CGSize) -> [CGRect] {
        struct Box { var rect: CGRect, last: CGRect, line: CGFloat }
        var boxes: [Box] = [], kept: [CGRect] = [], isOpen = false
        for passage in passages {
            guard let rect = outline(of: passage, page: page, size: size) else { continue }
            guard leftOut.contains(passage.id) else {
                kept.append(rect)
                isOpen = false
                continue
            }
            let line = (passage.areas.filter { $0.page == page }.map(\.height).max() ?? 0) * size.height
            if isOpen, let box = boxes.last, follows(rect, box.last, line: max(line, box.line)) {
                boxes[boxes.count - 1] = Box(rect: box.rect.union(rect), last: rect, line: line)
            } else { boxes.append(Box(rect: rect, last: rect, line: line)) }
            isOpen = true
        }
        let all = kept + boxes.map(\.rect)
        return boxes.map(\.rect).map { box in
            let column = all.filter { $0.minX < box.maxX && $0.maxX > box.minX }
            let left = column.map(\.minX).min() ?? box.minX, right = column.map(\.maxX).max() ?? box.maxX
            let wide = CGRect(x: left, y: box.minY, width: right - left, height: box.height)
            // Beside it is another column, or a part that does go out.
            return all.contains { $0 != box && $0.intersects(wide) } ? box : wide
        }
    }

    /// Black bars that follow each other without the paper between them. Each
    /// keeps its width: beside a short line there may be a picture that an AI
    /// does see.
    static func joined(_ areas: [PassageArea]) -> [PassageArea] {
        var all = areas
        func rect(_ area: PassageArea) -> CGRect { CGRect(x: area.x, y: area.y, width: area.width, height: area.height) }
        for (index, next) in areas.enumerated().dropFirst() where areas[index - 1].page == next.page {
            let last = areas[index - 1]
            guard follows(rect(next), rect(last), line: max(last.height, next.height)) else { continue }
            all[index - 1] = PassageArea(page: last.page, x: last.x, y: last.y, width: last.width, height: max(last.height, next.y - last.y))
        }
        return all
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
            ForEach(Array(DocumentPaneLayout.leftOutBoxes(passages, leftOut: leftOutIDs, page: number, size: size).enumerated()), id: \.offset) { _, box in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.59, green: 0.6, blue: 0.67).opacity(0.28))
                    .strokeBorder(PassageOutline.gray, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .padding(.horizontal, -12)
                    .padding(.vertical, -6)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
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
                // What is left out has its box already, shared with its neighbors.
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(line, style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: isHidden ? [1, 3] : []))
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

    static let gray = Color(red: 0.55, green: 0.56, blue: 0.65)

    /// The page is white in both appearances, so these don't change.
    private var line: Color {
        if isSelected { return .ctxAccent }
        return isHidden && !isLeftOut ? Self.gray : isHovered ? Self.gray.opacity(0.5) : .clear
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
