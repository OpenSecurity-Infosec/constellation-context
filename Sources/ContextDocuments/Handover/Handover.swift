import ContextDomain
import Foundation

/// One piece of an answer that hands a file to an AI. A picture always
/// carries a line of text, because some apps drop pictures.
///
/// There is no sound and no link: nothing in Context makes a sound file yet,
/// and a link to a file would have to hold its full path.
public enum Handover: Sendable, Equatable {
    case text(String)
    case picture(HandoverPicture)
    /// A JSON object.
    case data(Data)
}

/// Encoded bytes, ready to send, with none of the original's metadata.
public struct HandoverPicture: Sendable, Equatable {
    public let data: Data
    public let mimeType: String
    public let width: Int
    public let height: Int
    /// Says what the picture is. Sent as text just before it.
    public var label: String

    public var tokens: Int { PictureSize.tokens(width: width, height: height) }
    public var base64Count: Int { Self.base64Count(of: data.count) }

    static func base64Count(of bytes: Int) -> Int { (bytes + 2) / 3 * 4 }
}

public struct HandoverRequest: Sendable, Equatable {
    public enum Part: Sendable, Equatable {
        case whole
        /// Counted from 1. In a text file a page is 10,000 characters.
        case pages([Int])
        /// Fractions of the page as it is shown, from its top left.
        case region(PassageArea)
        /// One passage by id, with the part of the page it sits on.
        case passage(String)
    }

    public enum Form: String, Sendable, CaseIterable {
        case picture, words, data
    }

    public var part: Part
    /// Nil picks what suits the file: a picture for a picture, picture and
    /// words for a PDF, words for the rest.
    public var forms: Set<Form>?
    public var maxTokens: Int
    public var size: PictureSize
    /// False for an app that takes text only. It gets the words instead.
    public var takesPictures: Bool

    public static let defaultTokens = 8_000

    public init(part: Part = .whole, forms: Set<Form>? = nil, maxTokens: Int = defaultTokens,
                size: PictureSize = .standard, takesPictures: Bool = true) {
        self.part = part
        self.forms = forms
        self.maxTokens = maxTokens
        self.size = size
        self.takesPictures = takesPictures
    }
}

/// How large a picture a model sees. A larger one is scaled down on arrival,
/// so sending it only costs time.
/// https://platform.claude.com/docs/en/build-with-claude/vision
public struct PictureSize: Codable, Sendable, Equatable {
    public let longSide: Int
    /// The same page limits a picture's cost, which bites first on anything
    /// close to square.
    public let maxTokens: Int

    /// Claude 4.7 and later.
    public static let large = PictureSize(longSide: 2_576, maxTokens: 4_784)
    /// Older models, and any app we know nothing about.
    public static let standard = PictureSize(longSide: 1_568, maxTokens: 1_568)

    public static func tokens(width: Int, height: Int) -> Int {
        ((width + 27) / 28) * ((height + 27) / 28)
    }

    /// The largest size with the same shape that fits, or nil if `budget`
    /// leaves only a picture too small to read.
    func fit(width: Double, height: Double, maxScale: Double = 1, budget: Int = .max) -> (width: Int, height: Int)? {
        let limit = min(maxTokens, budget)
        guard width > 0, height > 0, width.isFinite, height.isFinite, limit > 0 else { return nil }
        let start = min(maxScale, Double(longSide) / max(width, height))
        var scale = start
        while true {
            let w = max(1, Int((width * scale).rounded())), h = max(1, Int((height * scale).rounded()))
            let cost = Self.tokens(width: w, height: h)
            if cost <= limit {
                let isTooSmall = scale < start && budget < maxTokens && max(w, h) < Self.smallestUseful
                return isTooSmall ? nil : (w, h)
            }
            scale *= min(0.995, (Double(limit) / Double(cost)).squareRoot())
        }
    }

    /// Below this a shrunk page can't be read, so it isn't worth sending.
    static let smallestUseful = 400
}

/// What one answer may use. Files come from strangers, so every step is
/// bounded in memory, size and time. Tests make these smaller.
public struct HandoverLimits: Sendable {
    /// Read in full, so this is also the most memory the file itself takes.
    public var fileBytes = 100 * 1_048_576
    /// Checked from the header, before anything is decoded.
    public var pixels = 80_000_000
    public var side = 50_000
    /// More than 20 pictures in one request to Claude brings stricter rules.
    public var pictures = 20
    /// One picture as base64. Claude refuses more than 5 MB on Amazon
    /// Bedrock and 10 MB elsewhere, so the stricter one.
    public var pictureBase64 = 5_000_000
    /// All pictures in one answer as base64. Answers stay in a conversation
    /// and are sent again with every turn, and some hosts refuse a request
    /// over 20 MB. This leaves room for a second answer.
    public var answerBase64 = 10_000_000
    /// For the whole answer. Many MCP clients give up after 60.
    public var seconds = 40.0
    /// For finding the words, so that a slow reader still leaves time for
    /// pictures.
    public var readerSeconds = 20.0

    public init() {}
}

/// Why nothing could be handed over. Carries no path and none of the file's
/// text.
public enum HandoverError: Error, Equatable, Sendable {
    case tooLarge(megabytes: Int)
    case tooManyPixels
    case damaged
    case locked
    case empty
    case tookTooLong
    case changedWhileReading
    /// The marks can't be matched to the file, so nothing may be shared.
    case marksUnclear
    /// A password or key was found in a picture, but not where it is.
    case secretNotPlaced
    /// A picture's words couldn't be read, so nobody knows what is in it.
    case wordsNotChecked
    /// macOS gets text recognition ready after an install or an update.
    case stillPreparing
    case noSuchPage(Int, of: Int)
    case noSuchPassage
    case noRegions
    case unreadable
    /// Too much earlier work is still running.
    case busy

    public var message: String {
        switch self {
        case .tooLarge(let megabytes): "This file is too large to hand over. The limit is \(megabytes) MB."
        case .tooManyPixels: "This picture has too many pixels to open safely. Ask the person for a smaller copy."
        case .damaged: "This file can't be opened. It may be damaged or cut short."
        case .locked: "This PDF is locked with a password. Ask the person to unlock it."
        case .empty: "This file has no pages."
        case .tookTooLong: "This took too long and was stopped. Ask for one page, or for a smaller part of it."
        case .changedWhileReading: "This file changed while Context was reading it. Try again."
        case .marksUnclear:
            "The person left out parts of this file, and Context can't tell where they are now. "
                + "Nothing can be shared until the person checks the marks in Context."
        case .secretNotPlaced:
            "This picture shows a password or key, and Context can't tell where, so it can't be blacked out and the picture is not sent."
        case .wordsNotChecked:
            "Context couldn't read the words in this picture, so it can't tell whether a password or key is among them. The picture is not sent. Try again."
        case .stillPreparing:
            "Context is still preparing to read pictures on this Mac after an install or update, so try again in a few minutes."
        case .noSuchPage(let page, let count):
            "There is no page \(page). This file has \(count) page\(count == 1 ? "" : "s"), counted from 1."
        case .noSuchPassage: "There is no such passage in this file."
        case .noRegions: "A region works only on a picture or a PDF page. Leave `region` out for this file."
        case .unreadable: "Context can't read this file."
        case .busy: "Context is still busy with earlier files. Try again in a minute."
        }
    }
}

/// A rough count that errs on the high side: about four letters of English
/// make a token, and other scripts use more bytes for each.
func textTokens(_ text: String) -> Int { (text.utf8.count + 2) / 3 }
