import Foundation

/// One parsed piece of a server-sent-event stream.
enum ServerSentEvent: Equatable {
    case delta(String)
    case usage(TokenUse)
    case model(String)
    case finishReason
    case done
    case serverError
}

/// Incremental SSE parser for OpenAI-compatible chat streams.
///
/// Bytes are buffered until a newline arrives, so chunks may split a
/// line anywhere -- including inside a multi-byte UTF-8 character,
/// which cannot contain a newline byte. CRLF endings, comment lines
/// (`: ...`), blank lines and non-`data:` fields are handled. Call
/// `finish()` at end of stream to flush a last line that has no
/// trailing newline.
struct ServerSentEventParser {
    private var buffer = Data()

    mutating func feed(_ chunk: Data) -> [ServerSentEvent] {
        buffer.append(chunk)
        var events: [ServerSentEvent] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[..<newline]
            buffer.removeSubrange(..<buffer.index(after: newline))
            events.append(contentsOf: Self.events(inLine: line))
        }
        return events
    }

    mutating func finish() -> [ServerSentEvent] {
        guard !buffer.isEmpty else { return [] }
        let line = buffer
        buffer.removeAll()
        return Self.events(inLine: line)
    }

    private static func events(inLine rawLine: Data.SubSequence) -> [ServerSentEvent] {
        var line = rawLine
        if line.last == 0x0D { line = line.dropLast() }  // CR of a CRLF ending
        // Decoding per complete line keeps split UTF-8 safe; invalid
        // bytes become replacement characters and simply fail JSON
        // parsing below, never a crash.
        let text = String(decoding: line, as: UTF8.self)
        if text.isEmpty || text.hasPrefix(":") { return [] }
        guard text.hasPrefix("data:") else { return [] }
        var payload = text.dropFirst(5)
        if payload.hasPrefix(" ") { payload = payload.dropFirst() }
        if payload.isEmpty { return [] }
        if payload == "[DONE]" { return [.done] }
        guard let json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else {
            return []
        }
        if let error = json["error"], !(error is NSNull) {
            return [.serverError]
        }
        var events: [ServerSentEvent] = []
        if let model = json["model"] as? String, !model.isEmpty {
            events.append(.model(model))
        }
        if let delta = textDelta(in: json), !delta.isEmpty {
            events.append(.delta(delta))
        }
        if hasFinishReason(in: json) {
            events.append(.finishReason)
        }
        if let usageObject = json["usage"] as? [String: Any], let use = TokenUse(json: usageObject) {
            events.append(.usage(use))
        }
        return events
    }

    /// True when `choices[0].finish_reason` is present and non-null.
    private static func hasFinishReason(in json: [String: Any]) -> Bool {
        guard let choices = json["choices"] as? [[String: Any]], let choice = choices.first,
              let reason = choice["finish_reason"], !(reason is NSNull)
        else { return false }
        return true
    }

    /// `choices[0]` delta text, in the shapes streaming APIs send:
    /// `delta.content` (string or text parts), a non-streaming-shaped
    /// `message.content`, or a legacy completions `text`.
    private static func textDelta(in json: [String: Any]) -> String? {
        guard let choices = json["choices"] as? [[String: Any]], let choice = choices.first else { return nil }
        if let delta = choice["delta"] as? [String: Any], let text = contentText(delta["content"]) {
            return text
        }
        if let message = choice["message"] as? [String: Any], let text = contentText(message["content"]) {
            return text
        }
        return choice["text"] as? String
    }

    private static func contentText(_ content: Any?) -> String? {
        if let string = content as? String { return string }
        if let parts = content as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        return nil
    }
}
