import ContextDomain
import ContextVault
import Foundation
import os
import Testing
@testable import ContextIndex

/// A disk that doesn't come back from some of its files, until it is let. As
/// with a note that is in iCloud only, or a server that is gone.
private final class StuckDisk: Sendable {
    private struct State { var isOpen = false; var inside = 0, begun = 0; var waiting: [DispatchSemaphore] = [] }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Holds the thread it is on.
    func pass() {
        let gate = DispatchSemaphore(value: 0)
        guard state.withLock({ state in
            state.begun += 1
            guard !state.isOpen else { return false }
            state.inside += 1
            state.waiting.append(gate)
            return true
        }) else { return }
        gate.wait()
        state.withLock { $0.inside -= 1 }
    }

    func open() {
        let all = state.withLock { state in
            defer { (state.isOpen, state.waiting) = (true, []) }
            return state.waiting
        }
        all.forEach { $0.signal() }
    }

    /// How many threads it holds.
    var inside: Int { state.withLock { $0.inside } }
    var begun: Int { state.withLock { $0.begun } }
}

@Suite(.serialized) struct LinkedHangTests {
    private struct Vault {
        let base = try! TempVault(), folder = try! TempVault()
        func source(_ id: String, _ disk: NoteDisk = NoteDisk()) -> LinkedVaultSource {
            LinkedVaultSource(SourceCard(id: id, name: id, kind: .obsidian), base: BaseVault(root: base.root, hiddenList: .onlyPrivate), disk: disk) { [root = folder.root] in
                ObsidianConnector(id: id, displayName: id, root: root)
            }
        }
    }

    /// Reads as always, but `stuck.md` only when the disk is let.
    private func disk(_ stuck: StuckDisk) -> NoteDisk {
        var disk = NoteDisk()
        disk.read = { [read = disk.read] path, url in
            if path == "stuck.md" { stuck.pass() }
            return try await read(path, url)
        }
        return disk
    }

    /// More questions than this Mac has cores, and each is given up for the
    /// next one, as when somebody types.
    @Test func aNoteThatHangsHoldsUpNobodyElse() async throws {
        let cloud = Vault(), here = Vault(), stuck = StuckDisk()
        defer { stuck.open() }
        try cloud.folder.write("stuck.md", "a robin")
        try here.folder.write("bird.md", "a robin")
        let far = cloud.source("cloud", disk(stuck)), near = here.source("here")
        let isLate = OSAllocatedUnfairLock(initialState: false)
        let asker = SourceAsker(wait: { _ in while !isLate.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) } })
        let end = ContinuousClock.now + .seconds(60)
        /// What is said until the healthy one has answered.
        func ask(_ text: String) async -> [String] {
            let heard = OSAllocatedUnfairLock(initialState: [String]())
            let asking = Task.detached(priority: .userInitiated) {
                for await event in asker.ask(text, [far, near]) {
                    heard.withLock { $0.append(event.source) }
                    if case .answered("here", _, _) = event { return }
                }
            }
            // Its own time to give up, on a thread that nothing here can hold.
            while ContinuousClock.now < end, !heard.withLock({ $0.contains("here") }) { try? await Task.sleep(for: .milliseconds(1)) }
            asking.cancel()
            return heard.withLock { $0 }
        }
        #expect(await ask("robin").contains("here"))
        #expect(try await eventually { stuck.inside == 1 })
        for number in 0..<3 * ProcessInfo.processInfo.activeProcessorCount {
            guard await ask("robin \(number)").contains("here") else { Issue.record("no answer from the healthy one at question \(number), \(stuck.inside) threads held"); return }
        }
        #expect(stuck.inside == 1 && stuck.begun == 1, "one read, whatever was asked since")
        // Its folder can still be counted, and it is said to be late.
        #expect(try await far.standing().count == 1)
        isLate.withLock { $0 = true }
        var events = asker.ask("robin", [far]).makeAsyncIterator()
        #expect(await events.next() == .late("cloud"))
        stuck.open()
        guard case .answered("cloud", let answer, _)? = await events.next() else { Issue.record("no answer when it is back"); return }
        #expect(answer.hits.map(\.path) == ["stuck.md"] && answer.unread == 0)
    }

    /// Those who wait for a look that hangs: one that is given up leaves at
    /// once, the others get their answers in the end.
    @Test func whoeverWaitsIsAnsweredOrLeaves() async throws {
        let cloud = Vault(), stuck = StuckDisk()
        defer { stuck.open() }
        try cloud.folder.write("stuck.md", "a robin and a wren")
        let source = cloud.source("cloud", disk(stuck))
        let first = Task { try await source.find("robin").hits.count }
        #expect(try await eventually { stuck.inside == 1 })
        let given = Task { try await source.find("robin").hits.count }, waits = Task { try await source.find("wren").hits.count }
        let left = OSAllocatedUnfairLock(initialState: false)
        Task { _ = await given.result; left.withLock { $0 = true } }
        given.cancel()
        #expect(try await eventually { left.withLock { $0 } })
        #expect(stuck.inside == 1)
        stuck.open()
        await #expect(throws: CancellationError.self) { try await given.value }
        #expect(try await first.value == 1)
        #expect(try await waits.value == 1)
        #expect(try await source.find("nowhere").hits.isEmpty)
    }

    /// As when Settings is opened again and again.
    @Test func aFolderThatHangsHoldsOneThread() async throws {
        let cloud = Vault(), stuck = StuckDisk()
        defer { stuck.open() }
        try cloud.folder.write("a.md", "robin")
        var disk = NoteDisk()
        disk.list = { [list = disk.list] root in
            stuck.pass()
            return try list(root)
        }
        let source = cloud.source("cloud", disk)
        let checks = (0..<10).map { _ in Task { try await source.standing().count } }
        #expect(try await eventually { stuck.inside == 1 })
        // Time for more of them, if there were any.
        for _ in 0..<100 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(stuck.inside == 1 && stuck.begun == 1)
        stuck.open()
        for check in checks { #expect(try await check.value == 1) }
        #expect(await !source.isHolding)
    }

    /// The preview of a note.
    @Test func aNoteThatHangsWhileItIsShownHoldsOneThread() async throws {
        let cloud = Vault(), stuck = StuckDisk()
        defer { stuck.open() }
        let source = cloud.source("cloud")
        let shown = (0..<10).map { number in Task {
            await source.read { vault in
                stuck.pass()
                return vault == nil ? -1 : number
            }
        } }
        #expect(try await eventually { stuck.inside == 1 })
        for _ in 0..<100 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(stuck.inside == 1 && stuck.begun == 1)
        stuck.open()
        for (number, one) in shown.enumerated() { #expect(await one.value == number) }
    }

    /// A search doesn't fetch what is in iCloud only. It says that something
    /// wasn't read, and the note is there by its name.
    @Test func whatIsOnlyInTheCloudIsNotFetched() async throws {
        let cloud = Vault(), isAway = OSAllocatedUnfairLock(initialState: true), read = OSAllocatedUnfairLock(initialState: [String]())
        try cloud.folder.write("Far robin.md", "a wren")
        try cloud.folder.write("near.md", "a robin")
        var disk = NoteDisk()
        disk.isAway = { file in file.path == "Far robin.md" && isAway.withLock { $0 } }
        disk.read = { [real = disk.read] path, url in
            read.withLock { $0.append(path) }
            return try await real(path, url)
        }
        let source = cloud.source("cloud", disk)
        let found = try await source.find("robin")
        #expect(Set(found.hits.map(\.path)) == ["Far robin.md", "near.md"] && found.unread == 1)
        #expect(read.withLock { $0 } == ["near.md"])
        isAway.withLock { $0 = false }
        let all = try await source.find("wren")
        #expect(all.hits.map(\.path) == ["Far robin.md"] && all.unread == 0)
    }
}
