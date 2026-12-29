import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import CoreGraphics
import Foundation
import ImageIO

/// What the pack's screen shows: just what the engine gives an AI, put into
/// words for the person. Made away from the main thread.
struct PackSeen: Sendable {
    var result: PackResult
    var rows: [ReadingFromRow]
    /// "2 passwords or keys were blacked out."
    var blackedOut: String?
    /// Boards to draw small, by path: that needs the main thread.
    var boards: [String: URL] = [:]
}

struct PackReader: Sendable {
    let assembler: PackAssembler

    func look(at path: String, context: ToolContext) async throws -> PackSeen {
        let tally = BlackOutTally()
        let result = try await BlackOutTally.$current.withValue(tally) {
            try await assembler.look(packPath: path, context: context)
        }
        var seen = PackSeen(result: result, rows: [], blackedOut: BlackOut.line(tally.count))
        for item in result.items {
            try Task.checkCancellation()
            seen.rows.append(Self.row(item, of: result, in: context.workspace.vault, for: context.agent))
            if case .board(let path, _) = item.item, item.isIncluded { seen.boards[path] = context.workspace.vault.url(forRelativePath: path) }
        }
        return seen
    }

    // MARK: - A row

    static func row(_ item: PackItemResult, of pack: PackResult, in vault: BaseVault, for agent: String?) -> ReadingFromRow {
        ReadingFromRow(
            id: item.index, item: item.item, title: title(item.item, in: vault), detail: detail(item), cost: item.tokens, tint: tint(item.item),
            thumb: thumb(item), leftOut: leftOut(item, of: pack, in: vault, for: agent))
    }

    static func title(_ item: PackItem, in vault: BaseVault) -> String {
        switch item {
        case .tag(let tag, _): return "Everything tagged #\(tag.hasPrefix("#") ? String(tag.dropFirst()) : tag)"
        case .unknown: return "A line Context can't read"
        case .note(let path), .file(let path, _, _), .board(let path, _), .table(let path, _):
            return TableNames.shown(name(of: path, in: vault))
        }
    }

    /// A note goes by its name. One that Context named after the time it was
    /// made goes by its first line.
    private static func name(of path: String, in vault: BaseVault) -> String {
        let name = (path as NSString).lastPathComponent
        if FileNames.isBoard(name) {
            let folder = vault.url(forRelativePath: path).deletingLastPathComponent()
            let twins = FileNames.twins(of: name, among: (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            // The other may only be what Context keeps beside the board.
            let isAlone = !twins.contains { (try? DocumentRecognizer.recognize(folder.appendingPathComponent($0)).kind) == .board }
            return isAlone ? FileNames.shown(name) : name
        }
        guard name.lowercased().hasSuffix(".md") else { return name }
        let stem = String(name.dropLast(3))
        guard stem.range(of: #"^\d{4}-\d{2}-\d{2} \d{6}( \d+)?$"#, options: .regularExpression) != nil,
              let handle = try? FileHandle(forReadingFrom: vault.url(forRelativePath: path)) else { return stem }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: 65_536)).flatMap(\.self).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let title = MarkdownDocument(parsing: start).title
        return title.isEmpty ? stem : String(title.prefix(80))
    }

    static func tint(_ item: PackItem) -> ThemeToken {
        switch item {
        case .note: .text
        case .file(let path, _, _): isPicture(path) ? .live : ending(path) == "pdf" ? .strategy : .text
        case .board: .accent
        case .table: .good
        case .tag: .warn
        case .unknown: .faint
        }
    }

    static func ending(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }
    static func isPicture(_ path: String) -> Bool { ["png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff"].contains(ending(path)) }

    /// What of it goes, read off the pieces that would be sent.
    static func detail(_ item: PackItemResult) -> String {
        guard item.isIncluded else { return "" }
        let pictures = item.pieces.count { if case .picture = $0 { true } else { false } }
        var parts: [String] = []
        switch item.item {
        case .note: parts.append("the note, as it is right now")
        case .file(let path, let pages, let wordsOnly):
            let isPDF = ending(path) == "pdf"
            if let pages, !pages.isEmpty { parts.append(PackManifest.pagesPhrase(pages)) }
            if isPicture(path) {
                parts.append(pictures > 0 ? "the picture itself" : "the words in the picture")
            } else if isPDF, pages == nil {
                parts.append(pictures > 0 ? (pictures == 1 ? "1 page" : "\(pictures) pages") : "all the words")
            } else if parts.isEmpty {
                parts.append("the words in it")
            }
            if isPDF, pictures == 0, wordsOnly || pages != nil { parts.append("words only") }
        case .board(_, let region):
            let isOnlyNamed = item.pieces.contains { if case .text(let text) = $0 { text.contains("Context can't read what is in") } else { false } }
            parts.append(isOnlyNamed ? "its name only, for now" : pictures > 0 ? (region == nil ? "a picture of it" : "a picture of one part") : "the words on it")
        case .tag: parts.append("\(item.notes) \(item.notes == 1 ? "note" : "notes") today, short versions")
        case .table(_, let query):
            parts.append("its name and size, no rows are copied")
            if query != nil { parts.append("with your question") }
        case .unknown: break
        }
        if item.markedOut > 0 { parts.append(item.markedOut == 1 ? "1 part blacked out" : "\(item.markedOut) parts blacked out") }
        if item.isCut { parts.append("only the first part fits") }
        return parts.joined(separator: ", ")
    }

    /// Why it does not go. An AI is never told which of these it was.
    static func leftOut(_ item: PackItemResult, of pack: PackResult, in vault: BaseVault, for agent: String?) -> String? {
        switch item.state {
        case .included: return nil
        case .overBudget: return "\(item.tokens.formatted()) more would pass the limit of \(pack.budget.formatted())"
        case .left(let reason): return sentence(reason)
        case .unavailable:
            guard let path = item.item.path else { return "it can't be read" }
            guard let url = place(path, in: vault), FileManager.default.fileExists(atPath: url.path) else { return "it is not in your notes any more" }
            if path.lowercased().hasSuffix(".md"), let data = try? Data(contentsOf: url), !PackManifest.mayOpen(String(decoding: data, as: UTF8.self), ai: agent) {
                return agent.map { "it is a Client data pack that doesn't list \(AgentLabel.title($0))" } ?? "it is a Client data pack, which only the AIs on its own list can open"
            }
            return "you keep it from AIs"
        }
    }

    private static func place(_ path: String, in vault: BaseVault) -> URL? {
        path.split(separator: "/").contains("..") ? nil : vault.url(forRelativePath: path)
    }

    /// The engine's sentence as the end of one.
    static func sentence(_ reason: String) -> String {
        var text = reason
        if text.hasSuffix(".") { text.removeLast() }
        guard let first = text.split(separator: " ").first, first != "Context", !first.dropFirst().contains(where: \.isUppercase) else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    // MARK: - Pictures

    /// Made of the very pictures that go, black parts and all.
    static func thumb(_ item: PackItemResult) -> ReadingFromThumb {
        let icon = plainIcon(item.item)
        guard case .file(let path, _, _) = item.item else { return ReadingFromThumb(icon: icon) }
        let isPicture = isPicture(path)
        var images: [CGImage] = []
        for case .picture(let picture) in item.pieces where images.count < (isPicture ? 1 : 2) {
            if let image = small(picture.data).map({ isPicture ? $0 : inked($0) }) { images.append(image) }
        }
        return ReadingFromThumb(icon: icon, shape: images.isEmpty ? .icon : isPicture ? .picture : .pages, images: images)
    }

    static func plainIcon(_ item: PackItem) -> KindIcon {
        switch item {
        case .note, .tag: .note
        case .file(let path, _, _): isPicture(path) ? .picture : .document
        case .board: .board
        case .table(let path, _): ["csv", "tsv"].contains(ending(path)) ? .grid : .database
        case .unknown: .page
        }
    }

    static func small(_ data: Data, longest: Int = 192) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longest,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// A page this small is a grey haze. Laid over itself its lines turn dark
    /// again, and what is blacked out can be told from what is not.
    private static func inked(_ page: CGImage) -> CGImage {
        let high = min(88, page.height), size = CGSize(width: page.width * high / max(page.height, 1), height: high)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: max(1, Int(size.width)), height: high, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return page }
        let frame = CGRect(origin: .zero, size: size)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(frame)
        ctx.interpolationQuality = .high
        ctx.setBlendMode(.multiply)
        for _ in 0..<3 { ctx.draw(page, in: frame) }
        return ctx.makeImage() ?? page
    }

    // MARK: - Last used

    struct Use: Identifiable, Equatable, Sendable {
        var agent: String
        var at: Date
        var id: String { agent }
    }

    /// The last time each AI opened the pack, newest first.
    static func uses(of path: String, in vault: BaseVault, now: Date) -> [Use] {
        var last: [String: Date] = [:]
        for record in LookupLog(vault: vault).records(now: now) where record.action == "read" && record.to.contains(path) {
            last[record.reader] = max(last[record.reader] ?? .distantPast, record.at)
        }
        return last.map { Use(agent: $0.key, at: $0.value) }.sorted { ($0.at, $1.agent) > ($1.at, $0.agent) }
    }

    /// No more than the log can say. It forgets, and it knows a pack by its place.
    static let noUses = "Not in the last \(Int(LookupLog.Limits().maxAge / 86_400)) days under this name, as far as Context knows."

    static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago" }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// An AI's name for a person: "claude-code" is Claude Code.
enum AgentLabel {
    static func title(_ name: String) -> String {
        if let known = ClientApp.written(name) { return known.title }
        guard name == name.lowercased(), !name.contains(" ") else { return name }
        let words = name.split(whereSeparator: { $0 == "-" || $0 == "_" }).joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
