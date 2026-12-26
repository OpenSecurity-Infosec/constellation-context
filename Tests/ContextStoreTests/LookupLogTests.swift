import ContextVault
import Foundation
import Testing
@testable import ContextStore

@Suite struct LookupLogTests {
    private final class Desk: Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lookup-log-\(UUID().uuidString)")
        var vault: BaseVault { BaseVault(root: root) }
        init() { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: root) }

        func put(_ path: String, _ text: String = "plain note") throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ step: Int, to: [String], from: [String] = [], at: Date? = nil) -> LookupRecord {
        LookupRecord(at: at ?? t0, reader: "servitor", run: "r-1", step: step, from: from,
                     via: LookupVia(kind: .tag, value: "vpn"), to: to, action: "read")
    }

    @Test func roundTripKeepsRelativePathsOnly() throws {
        let desk = Desk()
        try desk.put("Projects/Larkspur/docs/F-01.md")
        try desk.put("Projects/Larkspur/docs/F-02.md")
        let log = LookupLog(vault: desk.vault)
        #expect(log.append(record(1, to: ["Projects/Larkspur/docs/F-01.md"]), now: t0))
        #expect(log.append(record(2, to: ["Projects/Larkspur/docs/F-02.md"], from: ["Projects/Larkspur/docs/F-01.md"]), now: t0))
        let hops = log.records(now: t0)
        #expect(hops.map(\.step) == [1, 2])
        #expect(hops[1].from == ["Projects/Larkspur/docs/F-01.md"])
        let raw = try String(contentsOf: log.file, encoding: .utf8)
        #expect(!raw.contains(desk.root.path))
        #expect(raw.split(separator: "\n").count == 2)
    }

    @Test func privateNoteLeavesNoLine() throws {
        let desk = Desk()
        try desk.put("Scratch/secret.md", "# Plan\n\n#private\n")
        try desk.put("Scratch/open.md")
        let log = LookupLog(vault: desk.vault)
        #expect(!log.append(record(1, to: ["Scratch/secret.md"]), now: t0))
        #expect(!FileManager.default.fileExists(atPath: log.file.path))
        // Beside a public one: only the public one is named, also as the source.
        #expect(log.append(record(2, to: ["Scratch/open.md", "Scratch/secret.md"], from: ["Scratch/secret.md"]), now: t0))
        let raw = try String(contentsOf: log.file, encoding: .utf8)
        #expect(!raw.contains("secret"))
    }

    @Test func noteMadePrivateLaterDisappearsFromTheReader() throws {
        let desk = Desk()
        try desk.put("Scratch/a.md")
        try desk.put("Scratch/b.md")
        let log = LookupLog(vault: desk.vault)
        log.append(record(1, to: ["Scratch/a.md"]), now: t0)
        log.append(record(2, to: ["Scratch/b.md"], from: ["Scratch/a.md"]), now: t0)
        try desk.put("Scratch/a.md", "now #private")
        let hops = log.records(now: t0)
        #expect(hops.count == 1)
        #expect(hops[0].to == ["Scratch/b.md"])
        #expect(hops[0].from.isEmpty)
        // And a deleted note cannot be checked, so it is not named either.
        try FileManager.default.removeItem(at: desk.root.appendingPathComponent("Scratch/b.md"))
        #expect(log.records(now: t0).isEmpty)
    }

    @Test func notesInPlacesNoAIReadsAreNotLogged() throws {
        let desk = Desk()
        try desk.put("Clipboard/copy.md")
        try desk.put(".trash/old.md")
        try desk.put(".obsidian/app.json", "{}")
        let log = LookupLog(vault: desk.vault)
        for path in ["Clipboard/copy.md", ".trash/old.md", ".obsidian/app.json", "../outside.md", "/etc/hosts", "missing.md"] {
            #expect(!log.append(record(1, to: [path]), now: t0))
        }
    }

    @Test func sizeAndAgeAreCapped() throws {
        let desk = Desk()
        try desk.put("Scratch/a.md")
        var limits = LookupLog.Limits()
        limits.maxBytes = 4_000
        limits.maxAge = 3_600
        limits.maxLines = 10
        let log = LookupLog(vault: desk.vault, limits: limits)
        for step in 0..<200 { log.append(record(step, to: ["Scratch/a.md"], at: t0), now: t0) }
        let size = try #require(try FileManager.default.attributesOfItem(atPath: log.file.path)[.size] as? Int)
        #expect(size <= limits.maxBytes + 400)
        #expect(log.records(now: t0).count <= 10)
        // Old lines go on the next write, and the reader never shows them.
        let later = t0.addingTimeInterval(7_200)
        #expect(log.records(now: later).isEmpty)
        log.append(record(999, to: ["Scratch/a.md"], at: later), now: later)
        #expect(log.records(now: later).map(\.step) == [999])
        let raw = try String(contentsOf: log.file, encoding: .utf8)
        #expect(raw.split(separator: "\n").count == 1)
    }

    @Test func twoWritersDoNotLoseOrTearLines() async throws {
        let desk = Desk()
        try desk.put("Scratch/a.md")
        let vault = desk.vault
        let now = t0
        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<4 {
                group.addTask {
                    // Each has its own log value and its own descriptors, as two processes do.
                    let log = LookupLog(vault: vault)
                    for step in 0..<40 {
                        log.append(LookupRecord(at: now, reader: "w\(writer)", run: "r", step: step, to: ["Scratch/a.md"], action: "read"), now: now)
                    }
                }
            }
        }
        let hops = LookupLog(vault: vault).records(now: t0)
        #expect(hops.count == 160)
        #expect(Set(hops.map(\.reader)).count == 4)
    }

    @Test func damagedLinesAreSkipped() throws {
        let desk = Desk()
        try desk.put("Scratch/a.md")
        let log = LookupLog(vault: desk.vault)
        log.append(record(1, to: ["Scratch/a.md"]), now: t0)
        let handle = try FileHandle(forWritingTo: log.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{not json\n\n".utf8))
        try handle.close()
        log.append(record(2, to: ["Scratch/a.md"]), now: t0)
        #expect(log.records(now: t0).map(\.step) == [1, 2])
    }

    @Test func cleanRejectsEscapes() {
        #expect(LookupPath.clean("./Scratch//a.md") == "Scratch/a.md")
        #expect(LookupPath.clean("a/../b.md") == nil)
        #expect(LookupPath.clean("/abs.md") == nil)
        #expect(LookupPath.clean("") == nil)
        #expect(LookupPath.clean(String(repeating: "x", count: 300)) == nil)
    }
}
