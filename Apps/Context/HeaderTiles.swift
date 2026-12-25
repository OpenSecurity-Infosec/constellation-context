import SwiftUI

/// A small rounded tile behind a header icon. Hidden draws nothing at all,
/// not even the fill; the label stays in the accessibility tree. A quiet
/// fill at rest, a little stronger under the pointer.
struct HeaderTileLook: ViewModifier {
    var visible: Bool
    @State private var hovering = false

    static let size = CGSize(width: 24, height: 22)
    static let spacing: CGFloat = 4

    func body(content: Content) -> some View {
        content
            .frame(width: Self.size.width, height: Self.size.height)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(visible ? Color.primary.opacity(hovering ? 0.12 : 0.06) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { hovering = $0 }
    }
}

extension View {
    func headerTile(visible: Bool) -> some View { modifier(HeaderTileLook(visible: visible)) }
}
