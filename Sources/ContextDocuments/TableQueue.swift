import Dispatch

/// Reading a table file can keep a thread busy for seconds. Swift's shared
/// threads are as few as the processor's cores, and everything else in the app
/// waits for them. So each open file has a thread of its own, from opening on.
enum TableQueue {
    static func make() -> DispatchSerialQueue { DispatchSerialQueue(label: "context.table-file", qos: .userInitiated) }

    /// Runs `body` on `queue`, also after each time it has waited.
    static func run<T: Sendable>(on queue: DispatchSerialQueue, _ body: @Sendable () async throws -> T) async throws -> T {
        try await withTaskExecutorPreference(Executor(queue: queue)) { try await body() }
    }

    private final class Executor: TaskExecutor {
        let queue: DispatchSerialQueue
        init(queue: DispatchSerialQueue) { self.queue = queue }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }
}
