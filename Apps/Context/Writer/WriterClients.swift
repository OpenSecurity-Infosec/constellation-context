import ContextAI
import ContextDomain
import Foundation

/// Passwords and keys in what is sent are blacked out, in the system text
/// and the page alike, right before the request leaves. A request that
/// cannot be read is not sent: it fails closed.
struct CoveringTransport: ModelTransport {
    var base: any ModelTransport
    /// What the sources call a password. They come covered, so nobody could tell
    /// from them that the same word on the page is one.
    var unsent: (@Sendable () async -> [String])?
    /// Told what is about to leave, word for word.
    var sent: (@Sendable (WriterRequest) -> Void)?

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        guard var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]] else { throw ModelError.unreachable(host: "") }
        // All of them together: what the page calls a password is one in the
        // sources too.
        var texts: [String] = []
        for message in messages {
            switch message["content"] {
            case let text as String: texts.append(text)
            case let parts as [[String: Any]]: texts += parts.compactMap { $0["text"] as? String }
            default: throw ModelError.unreachable(host: "")
            }
        }
        var safe = BlackOut.cover(texts, hiding: await unsent?() ?? []).map(\.text)[...]
        let covered = messages.map { message -> [String: Any] in
            var message = message
            if message["content"] is String { message["content"] = safe.removeFirst() } else if let parts = message["content"] as? [[String: Any]] {
                message["content"] = parts.map { part -> [String: Any] in
                    var part = part
                    if part["text"] is String { part["text"] = safe.removeFirst() }
                    return part
                }
            }
            return message
        }
        json["messages"] = covered
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { throw ModelError.unreachable(host: "") }
        if let sent {
            func text(_ role: String) -> String {
                covered.filter { $0["role"] as? String == role }.map { message in
                    message["content"] as? String ?? (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                }.joined(separator: "\n\n")
            }
            sent(WriterRequest(system: text("system"), page: text("user"), model: json["model"] as? String))
        }
        return try await base.post(url, headers: headers, body: body)
    }
}

/// One client for each model in ⌃⇥ order, all made the way the app makes
/// them (the meter's gate and sink are in `base`).
enum WriterClients {
    /// `base` is the client for the suggest job; the first model keeps its
    /// thinking level and fallback, the others get neither, so that all of
    /// them are asked the same thing.
    static func make(models: [String], base: ModelClient, unsent: (@Sendable () async -> [String])? = nil, sent: (@Sendable (WriterRequest) -> Void)? = nil) -> [ModelClient] {
        models.enumerated().map { index, id in
            var client = base
            client.config.model = id
            if index > 0 {
                client.config.reasoningEffort = nil
                client.fallbackModel = nil
            }
            client.transport = CoveringTransport(base: base.transport, unsent: unsent, sent: sent)
            return client
        }
    }
}
