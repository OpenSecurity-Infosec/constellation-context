import Darwin
import Foundation

/// One pipe per consent. A second beginning, a hangup before the final,
/// a stale word or an impossible transition cancels the whole preview.
@MainActor
final class WalkthroughSpeech {
    private var bytes = [UInt8]()
    private var ready = false
    private var connected = false
    private let connectionDeadline: ContinuousClock.Instant
    private var greeted = false
    private var session: UUID?
    private var ended = false
    private var began: Int?
    private(set) var done = false
    var sampling: UUID? { ended ? nil : session }

    init(start: ContinuousClock.Instant = .now) {
        connectionDeadline = start + .seconds(3)
    }

    func update(_ fd: Int32, model: WalkthroughModel, at now: Int) -> Bool {
        guard greeted || ContinuousClock.now < connectionDeadline else { return false }
        var chunk = [UInt8](repeating: 0, count: 1024)
        let count = Darwin.read(fd, &chunk, chunk.count)
        if count < 0 {
            if errno == EAGAIN { connected = true; return true }
            return errno == EINTR
        }
        if count == 0 { return !connected }
        connected = true
        bytes += chunk.prefix(count)
        guard bytes.count <= 1024 else { return false }
        while let newline = bytes.firstIndex(of: 10) {
            let line = String(decoding: bytes[..<newline], as: UTF8.self)
            bytes.removeFirst(newline + 1)
            // The writer checks for a reader with an empty line before
            // starting the microphone and throughout capture.
            if line.isEmpty { greeted = true; continue }
            guard greeted else { return false }
            guard receive(line, model: model, at: now) else { return false }
        }
        return !done || bytes.isEmpty
    }

    func receive(_ line: String, model: WalkthroughModel, at now: Int) -> Bool {
        guard !done, model.isCurrent() else { return false }
        switch line {
        case "ready" where !ready:
            ready = true
            model.speechStatus = "Speak and point once"
        case "begin" where ready && session == nil:
            guard let id = model.beginPointing() else { return false }
            began = now
            session = id
            model.speechStatus = "Listening…"
        case "end" where session != nil && !ended:
            ended = true
            model.speechStatus = "Matching…"
        default:
            guard let session, let began, ended, model.isPointing(during: session), line.hasPrefix("words ") else { return false }
            let fields = line.dropFirst(6).split(separator: " ", omittingEmptySubsequences: false)
            guard fields.count <= 16 else { return false }
            var words = [Range<Int>]()
            for field in fields {
                let times = field.split(separator: ":", omittingEmptySubsequences: false)
                guard times.count == 2, let start = Int(times[0]), let end = Int(times[1]), start >= began - 1000,
                      start < end, start >= (words.last?.upperBound ?? 0), end <= now else { return false }
                words.append(start..<end)
            }
            model.preview(words: words, at: now, during: session)
            model.speechStatus = model.references.isEmpty ? "No clear match. Try again." : nil
            done = true
        }
        return true
    }
}
