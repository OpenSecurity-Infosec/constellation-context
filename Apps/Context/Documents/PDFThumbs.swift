import ContextDocuments
import ContextDomain
import SwiftUI

/// The pages round the one in sight, small, with black where an AI sees
/// nothing. A click shows that page.
struct PDFThumbs: View {
    static let size = CGSize(width: 76, height: 100)
    private static let gap: CGFloat = 16

    let place: PagePlace
    /// What is painted over, by page.
    let black: [Int: [PassageArea]]
    /// Another file has other pictures.
    let hash: String
    let load: (Int) async throws -> PagePicture

    /// One before the page in sight and the ones after it, as many as fit.
    static func numbers(round page: Int, of count: Int, width: CGFloat) -> [Int] {
        guard count > 0 else { return [] }
        let most = min(max(1, min(4, Int((width + gap) / (size.width + gap)))), count)
        let first = max(1, min(most > 2 ? page - 1 : page, count - most + 1))
        return Array(first..<first + most)
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .top, spacing: Self.gap) {
                ForEach(Self.numbers(round: place.number, of: place.count, width: proxy.size.width), id: \.self) { number in
                    PDFThumb(number: number, isShown: number == place.number, black: black[number] ?? [], load: load) { place.wanted = number }
                        .id("\(hash) \(number)")
                }
            }
        }
        .frame(height: 122)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages")
        .accessibilityIdentifier("library.pdf.pages")
    }
}

private struct PDFThumb: View {
    let number: Int
    let isShown: Bool
    let black: [PassageArea]
    let load: (Int) async throws -> PagePicture
    let show: () -> Void
    @State private var picture: PagePicture?

    var body: some View {
        Button(action: show) {
            VStack(spacing: 4) {
                ZStack(alignment: .topLeading) {
                    Color.ctx(.paperPage)
                    if let picture {
                        let page = DocumentPaneLayout.fittedRect(
                            in: PDFThumbs.size, pageSize: CGSize(width: picture.image.width, height: picture.image.height))
                        Image(decorative: picture.image, scale: 1).resizable().interpolation(.high)
                            .frame(width: page.width, height: page.height)
                            .offset(x: page.minX, y: page.minY)
                        ForEach(Array(black.enumerated()), id: \.offset) { _, area in
                            let rect = DocumentPaneLayout.rect(for: area, in: page)
                            Rectangle().fill(Color.black)
                                .frame(width: rect.width, height: max(rect.height, 1))
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
                }
                .frame(width: PDFThumbs.size.width, height: PDFThumbs.size.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay {
                    if isShown { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.ctx(.accent), lineWidth: 2).padding(-4) }
                }
                Text("\(number)")
                    .font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(Color.ctx(.secondary))
                    .frame(height: 18)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(number)" + (black.isEmpty ? "" : ", partly blacked out"))
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .task {
            guard (try? await Task.sleep(for: .milliseconds(80))) != nil else { return }
            picture = try? await load(number)
        }
    }
}
