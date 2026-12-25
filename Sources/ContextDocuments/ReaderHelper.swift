import ContextDomain
import CoreGraphics
import Darwin
import Foundation
import Synchronization

/// Runs `context-reader`, the small program that opens PDFs and pictures.
///
/// The system frameworks can't be interrupted inside a page, so time and
/// memory limits only work on a separate process (ADR-0003). It gets an open
/// file, not a path. It is killed when the caller cancels, when a limit is
/// passed, and always before this returns its place in the queue.
public struct ReaderHelper: Sendable {
    public struct Limits: Sendable {
        /// Since the last finished page.
        public var pageSeconds = 30.0
        /// For the whole file. A scan takes about a second a page.
        public var totalSeconds = 900.0
        public var memory = 1_536 * 1_048_576
        /// The answer is held in the app, so it is bounded too.
        public var output = 64 * 1_048_576
        /// How long a file waits for macOS to prepare Vision.
        public var visionSeconds = 180.0

        public init() {}

        func problem(sinceStart: Duration, sincePage: Duration, memory used: Int, output size: Int) -> VisualDocumentError? {
            if used > memory || size > output { return .tooMuchMemory }
            return sinceStart > .seconds(totalSeconds) || sincePage > .seconds(pageSeconds) ? .tookTooLong : nil
        }
    }

    /// Nil when it isn't where the app keeps it.
    let executable: URL?
    var limits: Limits

    public init(executable: URL? = ReaderHelper.installed, limits: Limits = Limits()) {
        self.executable = executable
        self.limits = limits
    }

    /// `Contents/Helpers`, seen from the app or from `contextctl`. Found from
    /// where this code was loaded, never from an environment variable.
    public static let installed: URL? = {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let name = info.dli_fname else { return nil }
        let folder = URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath().deletingLastPathComponent()
        var places = ["context-reader", "../Helpers/context-reader"]
        #if DEBUG
        places.append("../../../context-reader") // from inside the test bundle
        #endif
        return places.map { folder.appendingPathComponent($0).standardizedFileURL }
            .first { access($0.path, X_OK) == 0 }
    }()

    // MARK: - Jobs

    func passages(of file: DocumentFile, options: [String] = []) async throws -> [Passage] {
        let arguments = ["passages", file.format.rawValue] + options
        let start = ContinuousClock.now
        do { return try Self.passages(in: await run(arguments, on: file)) } catch VisualDocumentError.visionNotReady {
            // The first picture on this Mac or since an update, or macOS
            // threw the models away.
            if try await waitForVision(since: start) {
                do { return try Self.passages(in: await run(arguments + ["prepared"], on: file)) } catch VisualDocumentError.visionNotReady {}
            }
            // Once is enough. A PDF still has its own text.
            return try Self.passages(in: await run(arguments + ["blind"], on: file))
        }
    }

    private static func passages(in answer: Data) throws -> [Passage] {
        try replies(in: answer).flatMap { reply in
            guard case .page(let found) = reply else { throw VisualDocumentError.helperFailed }
            return found
        }
    }

    /// The lines before "done".
    private static func replies(in answer: Data) throws -> [ReaderReply] {
        var replies: [ReaderReply] = []
        var isDone = false
        for line in answer.split(separator: UInt8(ascii: "\n")) {
            guard !isDone, let reply = try? JSONDecoder().decode(ReaderReply.self, from: line) else {
                throw VisualDocumentError.helperFailed
            }
            switch reply {
            case .problem(let error): throw error
            case .done: isDone = true
            default: replies.append(reply)
            }
        }
        // Without this line the helper died on the way, and some of the file
        // would be missing without a word.
        guard isDone else { throw VisualDocumentError.helperFailed }
        return replies
    }

    /// The size of every page in points, as it is shown. An image is one page.
    public func pageSizes(of document: OpenedDocument) async throws -> [CGSize] {
        let answer = try await run(["sizes", document.file.format.rawValue], on: document.file)
        let sizes = try Self.replies(in: answer).flatMap { reply in
            guard case .sizes(let sizes) = reply else { throw VisualDocumentError.helperFailed }
            return sizes
        }
        guard !sizes.isEmpty, sizes.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { throw VisualDocumentError.helperFailed }
        return sizes
    }

    func pageCount(of file: DocumentFile) async throws -> Int {
        let answer = try await run(["count", file.format.rawValue], on: file)
        if let error = Self.problem(in: answer) { throw error }
        guard case .count(let count)? = try? JSONDecoder().decode(ReaderReply.self, from: answer), count > 0 else {
            throw VisualDocumentError.helperFailed
        }
        return count
    }

    /// A page or picture for an AI, with everything in `order.cover` painted over.
    func drawing(ofPage number: Int, in file: DocumentFile, _ order: PictureDrawing.Order) async throws -> PictureDrawing.Outcome {
        let order = String(decoding: try JSONEncoder().encode(order), as: UTF8.self)
        let answer = try await run(["draw", file.format.rawValue, String(number), order], on: file)
        if let error = Self.problem(in: answer) { throw error }
        guard let outcome = PictureDrawing.Outcome(answer: answer) else { throw VisualDocumentError.helperFailed }
        return outcome
    }

    /// One page as a picture for the person's own screen, with nothing painted
    /// over. It takes an `OpenedDocument` because only a file the helper has
    /// read completely may be shown.
    public func picture(ofPage number: Int, in document: OpenedDocument, longSide: Int) async throws -> PagePicture {
        let side = String(min(max(longSide, 1), PagePicture.maxLongSide))
        let answer = try await run(["page", document.file.format.rawValue, String(number), side], on: document.file)
        if let error = Self.problem(in: answer) { throw error }
        guard let picture = PagePicture(answer: answer) else { throw VisualDocumentError.helperFailed }
        return picture
    }

    private static func problem(in answer: Data) -> VisualDocumentError? {
        guard answer.count < 200, case .problem(let error)? = try? JSONDecoder().decode(ReaderReply.self, from: answer) else { return nil }
        return error
    }

    // MARK: - The process

    /// More would only fight over the same processor and memory.
    private static let turns = Turns(3)

    /// All the helper wrote, once it has finished on its own.
    func run(_ arguments: [String], on file: DocumentFile) async throws -> Data {
        guard let executable else { throw VisualDocumentError.helperMissing }
        try await Self.turns.take()
        let isStopped = Flag()
        let answer = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, any Error>) in
                let input = open(file.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard input >= 0 else {
                    Self.turns.give()
                    return done.resume(throwing: DocumentError.changedWhileReading)
                }
                Spawned.start(executable, arguments, input: input, limits, isStopped, answer: { done.resume(with: $0) }, gone: Self.turns.give)
            }
        } onCancel: { isStopped.set() }
        try file.checkUnchanged()
        return answer
    }

    // MARK: - Getting Vision ready

    /// Before Vision can read for a program it doesn't know, macOS prepares
    /// its models for that program: a minute or two on Apple silicon. It does
    /// so one program at a time for the whole Mac, and goes through with it
    /// even if the program that asked is gone. So many at once, or killing
    /// one and starting again, only make the line longer. That is why this is
    /// a job of its own: on a picture of our own, one at a time, and it goes
    /// on when nobody waits for it any more.
    ///
    /// Reading a picture does this when needed. Call it early to save the
    /// person the wait. Throws `visionNotReady` if it takes longer than
    /// anybody would wait. Ask again later.
    public func prepare() async throws {
        guard try await waitForVision(since: .now) else { throw VisualDocumentError.visionNotReady }
    }

    /// macOS is at it for this process right now.
    public static var isGettingReady: Bool { preparing.withLock { $0.values.contains { $0.state == .running } } }

    /// False if it can't be done on this Mac. Then a PDF is read without it.
    /// - Parameter start: when the caller began on its file. What was
    ///   prepared since then will do.
    private func waitForVision(since start: ContinuousClock.Instant) async throws -> Bool {
        guard let executable else { throw VisualDocumentError.helperMissing }
        let arguments = Self.waitsForVision ? ["prepare", "wait"] : ["prepare"]
        let key = [executable.path] + arguments
        let job = Self.preparing.withLock { current in
            if let job = current[key], !job.isWorthAnotherTry(since: start) { return job }
            let job = Preparation()
            current[key] = job
            var limits = limits
            (limits.pageSeconds, limits.totalSeconds) = (Preparation.seconds, Preparation.seconds)
            Spawned.start(executable, arguments, input: open("/dev/null", O_RDONLY | O_CLOEXEC), limits, Flag(), answer: job.finish, gone: {})
            return job
        }
        let end = ContinuousClock.now + .seconds(limits.visionSeconds)
        while true {
            switch job.state {
            case .ready: return true
            case .failed: return false
            case .elsewhere: throw VisualDocumentError.visionNotReady
            case .running:
                guard Self.waitsForVision, .now < end else { throw VisualDocumentError.visionNotReady }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// False for a caller with less time than preparing takes. The job starts
    /// all the same, and the caller is told `visionNotReady` at once.
    @TaskLocal static var waitsForVision = true

    private static let preparing = Mutex<[[String]: Preparation]>([:])

    final class Preparation: Sendable {
        /// Long, because others may be in line at macOS. Waiting costs nothing
        /// and ending it early would only bring it back later.
        static let seconds = 1_800.0
        enum State: Equatable { case running, ready(ContinuousClock.Instant), failed(ContinuousClock.Instant), elsewhere }
        private let current = Mutex(State.running)
        var state: State { current.withLock { $0 } }

        /// Something may have changed after an hour. Until then every file
        /// would wait for nothing.
        func isWorthAnotherTry(since start: ContinuousClock.Instant) -> Bool {
            switch state {
            // Whoever doesn't wait comes back later instead. If it still
            // doesn't work then, another round won't help.
            case .ready(let when): when < (waitsForVision ? start : start - .seconds(600))
            case .elsewhere: true
            case .failed(let when): ContinuousClock.now - when > .seconds(3_600)
            case .running: false
            }
        }

        func finish(_ answer: Result<Data, any Error>) {
            let reply = (try? answer.get()).flatMap { try? JSONDecoder().decode(ReaderReply.self, from: $0) }
            current.withLock { $0 = reply == .done ? .ready(.now) : reply == .problem(.visionNotReady) ? .elsewhere : .failed(.now) }
        }
    }
}

/// One line of the helper's answer.
enum ReaderReply: Codable, Equatable, Sendable {
    case page([Passage])
    case sizes([CGSize])
    case count(Int)
    case problem(VisualDocumentError)
    case done
}

private struct Spawned {
    private let id: pid_t
    private let output: Int32

    /// Runs on a thread of its own, because this blocks. Swift's shared
    /// threads and Dispatch's are few and could all end up waiting here.
    static func start(
        _ executable: URL, _ arguments: [String], input: Int32, _ limits: ReaderHelper.Limits, _ isStopped: Flag,
        answer give: @escaping @Sendable (Result<Data, any Error>) -> Void, gone: @escaping @Sendable () -> Void
    ) {
        Thread.detachNewThread {
            defer { gone() }
            let process = Spawned(executable, arguments, input: input)
            close(input)
            guard let process else { return give(.failure(VisualDocumentError.helperMissing)) }
            let result = Result { try process.answer(limits, isStopped) }
            kill(process.id, SIGKILL)
            give(result)
            // After the answer: a large process takes a while to go.
            process.reap()
        }
    }

    private init?(_ executable: URL, _ arguments: [String], input: Int32) {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return nil }
        ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        defer { close(ends[1]) }

        var files: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&files)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&files, input, 0)
        posix_spawn_file_actions_adddup2(&files, ends[1], 1)
        posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
        // It inherits those three files, no blocked signals and nothing else.
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let environment = ["HOME", "TMPDIR"].compactMap { name in
            ProcessInfo.processInfo.environment[name].map { "\(name)=\($0)" }
        }
        var id: pid_t = 0
        let result = Self.withCStrings([executable.path] + arguments) { arguments in
            Self.withCStrings(environment) { posix_spawn(&id, executable.path, &files, &attributes, arguments, $0) }
        }
        guard result == 0 else {
            close(ends[0])
            return nil
        }
        self.id = id
        output = ends[0]
    }

    private func answer(_ limits: ReaderHelper.Limits, _ isStopped: Flag) throws -> Data {
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let start = ContinuousClock.now
        var lastPage = start
        while true {
            var wait = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, 50)
            if isStopped.isSet { throw CancellationError() }
            let now = ContinuousClock.now
            if let problem = limits.problem(
                sinceStart: now - start, sincePage: now - lastPage, memory: memory, output: answer.count) { throw problem }
            guard ready > 0 else { continue }
            let count = read(output, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw VisualDocumentError.helperFailed }
            if count == 0 { return answer }
            answer.append(contentsOf: buffer[..<count])
            // One line for each page.
            if buffer[..<count].contains(UInt8(ascii: "\n")) { lastPage = now }
        }
    }

    /// Only this process may take the helper's exit status, so its id can't
    /// belong to another program before that.
    private func reap() {
        close(output)
        var status: Int32 = 0
        while waitpid(id, &status, 0) < 0, errno == EINTR {}
    }

    /// The number Activity Monitor shows. Compressed memory counts.
    private var memory: Int {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(id, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int(clamping: usage.ri_phys_footprint) : 0
    }

    private static func withCStrings<T>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> T) -> T {
        let copies = strings.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        return body(copies + [nil])
    }
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

/// Lets a few in at a time, in the order they came. Cancelling gives up the
/// place in the line at once.
final class Turns: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, any Error>)] = []

    init(_ count: Int) { free = count }

    func take() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, any Error>) in
                lock.withLock {
                    // Checked inside the lock, so a cancel is seen either
                    // here or below, never missed.
                    if Task.isCancelled { return turn.resume(throwing: CancellationError()) }
                    guard free > 0 else { return waiting.append((id, turn)) }
                    free -= 1
                    turn.resume()
                }
            }
        } onCancel: {
            lock.withLock {
                guard let at = waiting.firstIndex(where: { $0.id == id }) else { return }
                waiting.remove(at: at).turn.resume(throwing: CancellationError())
            }
        }
    }

    func give() {
        lock.withLock {
            if waiting.isEmpty { free += 1 } else { waiting.removeFirst().turn.resume() }
        }
    }
}
