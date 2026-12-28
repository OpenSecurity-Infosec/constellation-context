import AppKit
import ContextAI
import ContextDocuments
import ContextDomain
import ContextVault

/// What a drop needs from the rest of the app. The live one reads the real
/// settings and Keychain; tests pass their own.
@MainActor
struct DropEnvironment {
    var hasKey: () -> Bool
    /// The program that reads photos is there.
    var canRead: () -> Bool
    /// The client for the drop job, made the way the app makes them: with the
    /// meter's gate and sink in it.
    var client: () -> ModelClient
    /// The most tokens one request may use, from Settings → Models.
    var maxTokens: () -> Int? = { ContextSettings.shared.models.resolved(ModelJob.drop.rawValue)?.maxTokens }
    /// How the page finds its note, its file and its vault.
    var privacy: (ContextTextView) -> WriterPrivacy = { WriterExtension.privacy(for: $0) }
    var read: @Sendable (URL) async throws -> ReadPhoto
    var cut: @Sendable (URL, PhotoSpot) async throws -> PhotoCut
    /// How long a thing is held over another before anything happens.
    var delay: Duration = .milliseconds(300)
    var isOptionDown: () -> Bool = { NSEvent.modifierFlags.contains(.option) }

    static var live: DropEnvironment {
        DropEnvironment(
            hasKey: WriterEnvironment.live.hasKey, canRead: { ReaderHelper.installed != nil }, client: { AIConfig.client(for: .drop) },
            read: { try await ReadPhoto.read($0) }, cut: { try await PhotoCut.cut($0, $1) })
    }
}

/// The words in a photo and where they stand, read on this Mac. The photo
/// itself never goes to a model.
struct ReadPhoto: Sendable {
    struct Line: Equatable, Sendable {
        var text: String
        var spot: PhotoSpot
    }

    enum Failure: Error { case noPhoto }

    /// A larger file is no photo of a list.
    static let largest = 60 * 1_048_576

    var name: String
    var data: Data
    var lines: [Line]

    static func read(_ url: URL) async throws -> ReadPhoto {
        let helper = ReaderHelper(), document = try await DocumentRegistry([ImageReader(helper: helper)]).open(url)
        guard document.file.kind == .image, let size = try await helper.pageSizes(of: document).first else { throw Failure.noPhoto }
        // The person's own rows: a password on the photo is theirs to keep.
        // What goes to the model is blacked out later (`RowSorter`).
        let lines = document.passagesForPerson.compactMap { passage in
            passage.areas.first.flatMap { PhotoSpot($0, of: size) }.map { Line(text: passage.text, spot: $0) }
        }
        return ReadPhoto(name: url.lastPathComponent, data: try document.file.data(limit: largest), lines: lines)
    }
}

/// The part of a photo round one spot, to show where a row was read.
struct PhotoCut: @unchecked Sendable {
    var image: CGImage
    /// The spot in it, as shares of its width and height. Nil when the photo
    /// is another one now and doesn't reach that far.
    var spot: CGRect?

    /// Opens a picture without looking for words in it. For the person only.
    private struct JustShown: DocumentReader {
        let formats = ImageReader().formats
        func passages(of file: DocumentFile) async throws -> [Passage] { [] }
    }

    static func cut(_ url: URL, _ spot: PhotoSpot) async throws -> PhotoCut {
        let helper = ReaderHelper(), document = try await DocumentRegistry([JustShown()]).open(url)
        guard document.file.kind == .image, let size = try await helper.pageSizes(of: document).first else { throw ReadPhoto.Failure.noPhoto }
        let picture = try await helper.picture(ofPage: 1, in: document, longSide: PagePicture.maxLongSide)
        return cut(picture.image, of: size, spot)
    }

    /// The spot with enough round it to know the place again.
    static func cut(_ image: CGImage, of size: CGSize, _ spot: PhotoSpot) -> PhotoCut {
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard size.width > 0, CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(spot.rect) else { return PhotoCut(image: image, spot: nil) }
        let scale = all.width / size.width
        let place = CGRect(x: spot.rect.minX * scale, y: spot.rect.minY * scale, width: spot.rect.width * scale, height: spot.rect.height * scale)
        let width = min(all.width, max(place.width * 1.4, all.width * 0.5)), height = min(all.height, max(place.height * 4, width * 0.55))
        var part = CGRect(x: place.midX - width / 2, y: place.midY - height / 2, width: width, height: height)
        part.origin.x = min(max(0, part.minX), all.width - width)
        part.origin.y = min(max(0, part.minY), all.height - height)
        part = part.integral.intersection(all)
        guard let cut = image.cropping(to: part) else { return PhotoCut(image: image, spot: nil) }
        return PhotoCut(image: cut, spot: CGRect(
            x: (place.minX - part.minX) / part.width, y: (place.minY - part.minY) / part.height, width: place.width / part.width, height: place.height / part.height))
    }
}
