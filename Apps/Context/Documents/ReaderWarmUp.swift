import ContextDocuments

/// macOS needs a few minutes to get text recognition ready after an install
/// or an update. Started soon after launch, that is over before most people
/// open a picture. Nothing waits for it: when the app quits, the helper
/// finishes by itself.
///
/// The helper itself runs as usual: macOS does the work for it, and does it
/// many times slower for a program of low priority. Whoever opens a picture
/// meanwhile would wait for that.
enum ReaderWarmUp {
    @discardableResult
    static func start(
        after wait: Duration = .seconds(10),
        prepare: @escaping @Sendable () async throws -> Void = { try await ReaderHelper().prepare() }
    ) -> Task<Void, Never> {
        Task.detached(priority: .background) {
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            // Whoever opens a picture later is told if it didn't work.
            try? await prepare()
        }
    }
}
