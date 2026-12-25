import ContextDocuments
import ContextDomain
import SwiftUI

/// A picture fitted in the pane, with zoom to full size and the passages
/// a person can mark "leave out" shown on it. The separate picture screen
/// was removed, so this is the whole surface.
///
/// Values and closures in: the host passes the picture from `ReaderHelper`,
/// so the app doesn't decode the file itself. No window hosts this yet.
struct ImagePane: View {
    let title: String
    let picture: PagePicture
    let passages: [Passage]
    let leftOutIDs: Set<String>
    /// Save `Passage.mark`, not the id.
    let onToggleLeaveOut: (Passage) -> Void

    @State private var fullSize = false
    @State private var selection = PassageSelection()
    @FocusState private var isFocused: Bool

    private var pixelSize: CGSize { CGSize(width: picture.image.width, height: picture.image.height) }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if fullSize {
                    ScrollView([.horizontal, .vertical]) { page(pixelSize) }
                } else {
                    page(DocumentPaneLayout.fittedRect(in: proxy.size, pageSize: pixelSize).size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay(alignment: .bottomTrailing) { sizeButton }
        }
        .background(Color.ctxEditorBackground)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .marksPassagesWithKeys(passages, selection: selection, toggle: onToggleLeaveOut)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func page(_ size: CGSize) -> some View {
        MarkablePage(
            picture: picture, number: 1, size: size, passages: passages, leftOutIDs: leftOutIDs,
            selected: selection.id, onOpenLink: { _ in }, onToggleLeaveOut: onToggleLeaveOut)
    }

    private var sizeButton: some View {
        Button {
            fullSize.toggle()
        } label: {
            Label(fullSize ? "Fit to pane" : "Full size", systemImage: fullSize ? "arrow.down.left.and.arrow.up.right" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(12)
    }
}
