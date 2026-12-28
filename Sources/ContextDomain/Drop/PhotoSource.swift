import CoreGraphics
import Foundation

/// A box in a photo, in its own pixels from the top left, as it is shown.
public struct PhotoSpot: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }

    /// From what the text recognizer says: fractions of a picture this large.
    /// Never less than what was read. Nil when it isn't in the picture.
    public init?(_ area: PassageArea, of size: CGSize) {
        guard size.width >= 1, size.height >= 1, size.width < 1_000_000, size.height < 1_000_000,
              [area.x, area.y, area.width, area.height].allSatisfy(\.isFinite) else { return nil }
        func place(_ part: Double, _ all: Double) -> Double { (min(max(part, 0), 1) * all * 1_000).rounded() / 1_000 }
        let left = place(area.x, size.width).rounded(.down), top = place(area.y, size.height).rounded(.down)
        let right = place(area.x + area.width, size.width).rounded(.up), bottom = place(area.y + area.height, size.height).rounded(.up)
        guard right > left, bottom > top else { return nil }
        self.init(x: Int(left), y: Int(top), width: Int(right - left), height: Int(bottom - top))
    }

    /// The box round both.
    public func union(_ other: PhotoSpot) -> PhotoSpot {
        let left = min(x, other.x), top = min(y, other.y)
        return PhotoSpot(
            x: left, y: top, width: max(x + width, other.x + other.width) - left, height: max(y + height, other.y + other.height) - top)
    }

    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Where a row came from: `photo.png#x,y,w,h`, as its note keeps it in
/// `source`. The photo goes by its name when it is beside the note, else by
/// its path in the vault.
public struct PhotoSource: Equatable, Sendable {
    /// The key in the front matter.
    public static let key = "source"
    /// The values that were guessed and that the person has neither kept nor
    /// changed yet, each as `severity: High`. The page shows a "?" behind
    /// those, as long as the note still says that value.
    public static let guessedKey = "guessed"

    public static func guess(_ key: String, _ value: String) -> String { key + ": " + value }

    public static func guess(_ text: String) -> (key: String, value: String)? {
        text.range(of: ": ").map { (String(text[..<$0.lowerBound]), String(text[$0.upperBound...])) }
    }

    /// Endings of files the text recognizer reads.
    public static let endings: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff"]

    public var photo: String
    public var spot: PhotoSpot

    public init(photo: String, spot: PhotoSpot) { (self.photo, self.spot) = (photo, spot) }

    /// Nil for any other source a person writes there, such as a web address.
    public init?(_ text: String) {
        guard let hash = text.lastIndex(of: "#") else { return nil }
        let photo = String(text[..<hash]), parts = text[text.index(after: hash)...].split(separator: ",", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in part.allSatisfy({ ("0"..."9").contains($0) }) ? Int(part) : nil }
        guard parts.count == 4, numbers.count == 4, numbers.allSatisfy({ $0 < 1_000_000 }), numbers[2] > 0, numbers[3] > 0,
              Self.endings.contains((photo as NSString).pathExtension.lowercased()), !photo.contains("://"),
              !photo.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0.hasPrefix(".") })
        else { return nil }
        self.init(photo: photo, spot: PhotoSpot(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
    }

    public var text: String { "\(photo)#\(spot.x),\(spot.y),\(spot.width),\(spot.height)" }
}
