import ContextDomain
import CoreGraphics
import Foundation

/// A page or image as the helper drew it. The pixels come raw, so the app
/// never decodes a stranger's file.
public struct PagePicture: Sendable {
    public struct Link: Codable, Sendable, Equatable {
        public let area: PassageArea
        public let url: URL

        public init(area: PassageArea, url: URL) {
            self.area = area
            self.url = url
        }

        /// Web pages only. A PDF can also point at files and programs.
        static func isAllowed(_ url: URL) -> Bool {
            ["http", "https"].contains(url.scheme?.lowercased()) && url.host()?.isEmpty == false
        }
    }

    struct Header: Codable {
        let width: Int
        let height: Int
        let links: [Link]
    }

    public static let maxLongSide = 4_000

    public let image: CGImage
    public let links: [Link]

    public init(image: CGImage, links: [Link] = []) {
        self.image = image
        self.links = links.filter { Link.isAllowed($0.url) }
    }

    /// A line of JSON, then four bytes for each pixel.
    static func answer(_ context: CGContext, links: [Link]) throws -> Data {
        guard let bytes = context.data, context.bytesPerRow == context.width * 4 else { throw VisualDocumentError.damaged }
        var answer = try JSONEncoder().encode(Header(width: context.width, height: context.height, links: links))
        answer.append(UInt8(ascii: "\n"))
        answer.append(Data(bytes: bytes, count: context.height * context.bytesPerRow))
        return answer
    }

    init?(answer: Data) {
        guard let end = answer.firstIndex(of: UInt8(ascii: "\n")),
              let header = try? JSONDecoder().decode(Header.self, from: answer[..<end]),
              (1...Self.maxLongSide).contains(header.width), (1...Self.maxLongSide).contains(header.height),
              case let pixels = Data(answer[(end + 1)...]), pixels.count == header.width * header.height * 4,
              let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                  width: header.width, height: header.height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: header.width * 4, space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: Self.layout),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        self.init(image: image, links: header.links)
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let layout = CGImageAlphaInfo.noneSkipLast.rawValue

    /// A white sheet in the layout above.
    static func sheet(width: Int, height: Int) throws -> CGContext {
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: layout)
        else { throw VisualDocumentError.damaged }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
}
