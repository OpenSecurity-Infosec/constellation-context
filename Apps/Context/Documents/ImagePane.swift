import AppKit
import ContextDomain
import SwiftUI

/// A picture fitted in the pane, with zoom to full size and the passages
/// a person can mark "leave out" shown on it. The separate picture screen
/// was removed, so this is the whole surface (see the C18 report).
///
/// Values and closures in: the host passes the decoded image and its pixel
/// size (no disk access in the view), the file's passages, the left-out
/// ids, and what a tap on an outline does. No window hosts this yet.
struct ImagePane: View {
    let title: String
    let image: NSImage
    let pixelSize: CGSize
    let passages: [Passage]
    let leftOutIDs: Set<String>
    let onToggleLeaveOut: (String) -> Void

    @State private var fullSize = false

    var body: some View {
        GeometryReader { proxy in
            let fitted = DocumentPaneLayout.fittedRect(in: proxy.size, pageSize: pixelSize)
            ZStack(alignment: .bottom) {
                if fullSize {
                    ScrollView([.horizontal, .vertical]) {
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: image)
                                .resizable()
                                .frame(width: pixelSize.width, height: pixelSize.height)
                            PassageOverlayRects(
                                fitted: CGRect(origin: .zero, size: pixelSize),
                                passages: passages,
                                leftOutIDs: leftOutIDs,
                                onToggleLeaveOut: onToggleLeaveOut
                            )
                        }
                        .frame(width: pixelSize.width, height: pixelSize.height, alignment: .topLeading)
                    }
                } else {
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: image)
                            .resizable()
                            .frame(width: fitted.width, height: fitted.height)
                            .offset(x: fitted.minX, y: fitted.minY)
                        PassageOverlayRects(
                            fitted: fitted,
                            passages: passages,
                            leftOutIDs: leftOutIDs,
                            onToggleLeaveOut: onToggleLeaveOut
                        )
                        .offset(x: fitted.minX, y: fitted.minY)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }

                Button {
                    fullSize.toggle()
                } label: {
                    Label(fullSize ? "Fit to pane" : "Full size", systemImage: fullSize ? "arrow.down.left.and.arrow.up.right" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .accessibilityLabel(title)
        }
    }
}
