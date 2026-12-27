import AppKit
import ContextIndex
import ContextStore
import ContextVault
import Foundation

/// Where the map gets its notes and what was read, for the vault of now.
struct MapSource: Sendable {
    var reader: IndexReader
    var vault: BaseVault
}

/// What the map shows. Reads and works out everything off the main thread, one
/// thing after another, and says so only when something is different.
@MainActor
final class MapModel {
    /// Why there is less on the map than one expects, in words for the person.
    enum Notice: Equatable, Sendable {
        case reading, noNotes
        /// Nothing looked up yet, or not in the time the log goes back.
        case noLookups(ever: Bool)
        case hiddenListUnknown
        case failed(String)

        var text: String {
            switch self {
            case .reading: "Context is still reading your notes. They show up here when it's done."
            case .noNotes: "There are no notes here yet. Write one, and it shows up as a dot."
            case .noLookups(ever: false): "No AI has looked anything up yet. When one reads your notes through Context, its way lights up here."
            case .noLookups(ever: true): "No AI has read any of these notes in the last two weeks. When one does, its way lights up here."
            case .hiddenListUnknown: "Context can't tell which notes you keep from AIs, so the map shows none. You can put this right in Settings, AIs, at “No AI ever sees”."
            case .failed(let reason): reason
            }
        }
    }

    private(set) var scene = MapScene.empty
    private(set) var trails: [MapTrail] = []
    private(set) var notice: Notice? = .reading
    /// More to say about the notes themselves, such as that none has a tag.
    private(set) var remark: String?
    private(set) var hasLoaded = false
    /// Brightness goes by this, and it moves on only when it would be seen.
    private(set) var now: Date

    /// Called when something is different, and never otherwise.
    var onChange: () -> Void = {}

    private let source: @MainActor () -> MapSource?
    private let memory: MapMemory
    private let clock: () -> Date
    private var isGraphOld = true, isLogOld = true
    private var logSeen: LogStamp?
    private var records: [LookupRecord] = []
    private var logEver = false
    private var problem: Notice?
    private var root: URL?
    private var nextLoad = ContinuousClock.now
    private var loop: Task<Void, Never>?
    private var turn: Task<Void, Never>?

    init(source: @escaping @MainActor () -> MapSource?, memory: MapMemory = MapMemory(), clock: @escaping () -> Date = { Date() }) {
        (self.source, self.memory, self.clock, self.now) = (source, memory, clock, clock())
    }

    /// Light runs along the ways only while an AI reads.
    var isLive: Bool { trails.contains { $0.isLive(at: now) } }

    // MARK: - Keeping up

    /// Looks for new look-ups every `pause`, which is one question to the disk
    /// about one file. `isWatched` is false while nobody can see the map.
    func start(every pause: Duration = .seconds(1), isWatched: @escaping @MainActor () -> Bool = { true }) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if isWatched() { await self?.refresh() }
                try? await Task.sleep(for: pause)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Some note is different, or may be: private now, gone, or another vault's.
    func notesChanged() { (isGraphOld, isLogOld) = (true, true) }

    /// One look at what is new. A second call waits for the first.
    func refresh() async {
        let before = turn
        let next = Task {
            await before?.value
            await self.look()
        }
        turn = next
        await next.value
    }

    /// The log's file as it was read last.
    private struct LogStamp: Equatable, Sendable {
        var size: Int64, modified: Double, number: UInt64

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            (size, number) = (Int64(info.st_size), info.st_ino)
            modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        }
    }

    private func look() async {
        guard let source = source() else { return take(scene: self.scene.graph.noteCount == 0 ? self.scene : .empty, problem: .reading) }
        var scene = self.scene
        if let root, root != source.vault.root {
            // Nothing of the earlier vault stays on screen meanwhile.
            (isGraphOld, isLogOld, records, scene, nextLoad) = (true, true, [], .empty, .now)
        }
        root = source.vault.root
        if isGraphOld, nextLoad <= .now {
            isGraphOld = false
            let start = ContinuousClock.now, old = scene
            let result = await Self.load(source.reader, old, after: memory.scene(of: source.vault.root))
            // A large vault that changes all the time is not read all the time.
            nextLoad = .now + min((.now - start) * 5, .seconds(10))
            switch result {
            case .success(let new):
                (scene, problem) = (new, nil)
                memory.keep(new, of: source.vault.root)
            case .failure(let error):
                // What was there may be private by now, so it goes.
                (scene, problem) = (scene.graph.noteCount == 0 ? scene : .empty, error.notice)
                isGraphOld = true
            }
        }
        let log = LookupLog(vault: source.vault), time = clock()
        let stamp = await Task.detached { LogStamp(log.file) }.value
        if isLogOld || stamp != logSeen {
            (isLogOld, logSeen, logEver) = (false, stamp, stamp != nil)
            records = await Task.detached(priority: .userInitiated) { log.records(now: time) }.value
        }
        let (records, graph) = (records, scene.graph)
        let trails = await Task.detached(priority: .userInitiated) { MapTrail.all(records, in: graph, now: time) }.value
        take(scene: scene, problem: problem, trails: problem == nil ? trails : [], time: time)
    }

    private func take(scene: MapScene, problem: Notice?, trails: [MapTrail] = [], time: Date? = nil) {
        let time = time ?? clock()
        var notice = problem
        if notice == nil { notice = scene.graph.noteCount == 0 ? .noNotes : trails.isEmpty ? .noLookups(ever: logEver) : nil }
        var remarks: [String] = []
        if scene.graph.noteCount > 1, scene.graph.isLoose { remarks.append("None of your notes has a tag or a link to another yet, so no lines join them.") }
        if scene.isTruncated { remarks.append("These are your \(scene.graph.noteCount.formatted()) newest notes and files; there are more.") }
        let remark = remarks.isEmpty ? nil : remarks.joined(separator: " ")
        let isSame = hasLoaded && scene.id == self.scene.id && trails == self.trails && notice == self.notice && remark == self.remark
            && Self.looks(trails, at: self.now) == Self.looks(trails, at: time)
        guard !isSame else { return }
        (self.scene, self.trails, self.notice, self.remark, now, hasLoaded) = (scene, trails, notice, remark, time, true)
        onChange()
    }

    /// All that time alone changes on the map.
    private static func looks(_ trails: [MapTrail], at now: Date) -> [String] {
        trails.map { trail in
            "\(trail.isLive(at: now)) \(ago(trail.last, now: now) ?? "") "
                + (trail.hops.map(\.at) + trail.lights.map(\.at)).map { "\(MapTrail.strength($0, now: now))" }.joined(separator: " ")
        }
    }

    /// "20 minutes ago". Nothing for what is as good as now.
    static func ago(_ at: Date, now: Date) -> String? {
        let minutes = Int(now.timeIntervalSince(at) / 60)
        func say(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s") ago" }
        switch minutes {
        case ..<2: return nil
        case ..<60: return say(minutes < 10 ? minutes : minutes / 5 * 5, "minute")
        case ..<1_440: return say(minutes / 60, "hour")
        default: return say(minutes / 1_440, "day")
        }
    }

    // MARK: - Off the main thread

    /// It may be over at the next look, so it is tried again.
    private struct Failure: Error { var notice: Notice }

    private nonisolated static func load(_ reader: IndexReader, _ old: MapScene, after before: MapScene?) async -> Result<MapScene, Failure> {
        do {
            let new = MapScene(items: try await reader.mapItems(), after: before)
            return .success(new.looks(like: old) ? old : new)
        } catch is HiddenListError {
            return .failure(Failure(notice: .hiddenListUnknown))
        } catch let error as IndexError {
            return .failure(Failure(notice: [.noIndex, .notBuilt, .otherVault].contains(error) ? .reading : .failed(error.message)))
        } catch {
            return .failure(Failure(notice: .failed("Context can't read your notes just now. It tries again.")))
        }
    }
}
