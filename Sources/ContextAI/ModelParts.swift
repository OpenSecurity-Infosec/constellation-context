import Foundation

/// One piece of what a model is asked: words, or a picture with a
/// short label. Pictures go before the question and each one gets a
/// text line beside it, because not every app on the way passes the
/// picture itself on.
public enum ModelPart: Equatable, Sendable {
    case text(String)
    case image(Data, mime: String, label: String)

    /// Only these formats are accepted by the models we call.
    public static let acceptedMimeTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// All the words of the parts, in order, with picture labels:
    /// what a token estimate and a usage fallback are counted on.
    /// Picture bytes never appear here.
    static func text(of parts: [ModelPart]) -> String {
        parts.compactMap { part -> String? in
            switch part {
            case .text(let text): text
            case .image(_, _, let label): label
            }
        }.joined(separator: "\n")
    }

    /// The `content` of the user message. One text part is a plain
    /// string (the body the plain call always sent); anything else is
    /// OpenAI-style content parts, with a text line before each picture.
    static func content(of parts: [ModelPart]) -> Any {
        if parts.count == 1, case .text(let only) = parts[0] { return only }
        var out: [[String: Any]] = []
        for part in parts {
            switch part {
            case .text(let text):
                out.append(["type": "text", "text": text])
            case .image(let data, let mime, let label):
                if !label.isEmpty { out.append(["type": "text", "text": label]) }
                out.append([
                    "type": "image_url",
                    "image_url": ["url": "data:\(mime);base64,\(data.base64EncodedString())"],
                ])
            }
        }
        return out
    }
}
